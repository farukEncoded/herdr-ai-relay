# AI Relay

Turn Claude Code, Codex and Antigravity into one dev team. Give it a goal: one agent plans, one builds, one tests
and one reviews, each in its own Herdr tab, handing the work over through a shared `.ai/` memory until the reviewer
signs off. No copy-pasting between agents, no babysitting approvals. Start it with one click or by typing `relay` in
any agent, watch every stage in one panel, or let it run overnight on its own git branch. When an agent's plan runs
out, the relay switches model or hands the stage to another agent (optionally OpenCode on cheap OpenRouter models),
and it measures every model so you can see which ones are worth it.

![AI Relay](preview.png)

## What you see

- **Panel** (`ai-relay-kit`, docked right, 300 px; a 44 px rail under 160 px). Header row: "Project", the
  project's folder name, a state pill (Not set up / Idle / Agent active / Relay running / Paused), a ⌘ button
  (AI commands) and a ✦ button (setup). Body, scrolling: a row of 28 px icon buttons (Continue with Claude /
  Codex / Antigravity, review, relay, handoff); the relay card (relay icon, state pill, "Stage 3 · tester ·
  Codex", fix round, verdict pill, "Needs you" box when the relay asks something, totals line "3 of up to 13
  stages done · 1 h 12 min · 412k tokens", queue rows and stage rows with role pills in ansi4/6/3/5, Pause/Resume
  and Stop); "Plan usage" with 5 h and week bars for Claude and Codex (green, amber ≥70 %, red ≥90 %), under each a
  line "Safe until ~HH:MM at this pace · reserve 25 % kept for you" (or "Over 75 %: new stages go to other agents"),
  Antigravity's outages ("Out: opus until 17:06"), and an OpenCode · OpenRouter row with a paid-budget bar for the
  week; "Models" (report summary, top three suggestions, Open report / Update / Apply n safe) and, with OpenCode, a
  "Model scout" card (time, models queued to measure, Refresh; per role a pill with the first choice and the best
  two, tooltip with scores; proposals "executor: kimi-k3.1-pro instead of glm-5.3" with Accept / Dismiss 30 days); a ↻ mark in ansi5 on
  stages that fell back (tooltip: what switched and why); "Next"
  (first five of STATE's Next), "Status" (two lines, expandable), "Recent" (last four LOG lines with agent
  icon and role), "Blockers" in the blocked color.
- **Setup screen** (same panel): seven numbered cards on the background color with a 1 px border and 9 px
  radius: 1 Agents and tools (found pill in ansi2, or an amber "missing · install page ↗" chip), 2 Relay files,
  3 Shared protocol in each agent's rules (one row per agent with its file and an Add block button),
  4 The relay command (PATH), 5 Herdr + menu, 6 OpenCode + OpenRouter (optional: found/key pills, the key
  command to copy, links to opencode.ai and the OpenRouter keys page), 7 Live usage and model report (Turn on). Done (primary) and Remove… (danger, asks twice) at the bottom.
- **Start AI relay** dialog (600 × 820): Project (folder, set up/new pill, Change…), Goal input, Team (only with
  more than one team), Run type segments (Full, Build, Review, Queue) with a one-line description, Who does what
  (per role, three agent segments), Fix rounds 0–5 and "Ask me before each fix round", Quality (Default (High) /
  Standard / High / Max, a tip each; Max adds an ansi3 line about extra credits and the second opinion), a toggle row
  "Advanced: effort and model per role" (chevron) holding Effort (Recommended / Agent default / Custom per role;
  executor only High/XHigh/Max) and Model (Agent default / Custom), a summary line (adds "Quality: <level>." when one
  is picked), an estimate line from your past stages (minutes, plan use, OpenRouter cost, per fix round),
  Cancel / Start relay. Quality and the Advanced state are remembered per project; Advanced starts open when effort
  or model is not the default.
- **AI commands** popup (520 wide, top): filter input, rows with icon, "AI: …" title and key.
- **Terminals** popup (`ai-relay-kit-terminals`, 760 wide, top): filter input and a count; every live terminal,
  grouped by machine and space in Herdr's order. Row: status dot, the ID in the mono font, tab · agent, the relay
  that owns it ("project · tester (stage 3)", accent while live, "· ended" after) and a *copy* button. Up/Down,
  PgUp/PgDn, Enter goes to it (a terminal with no tab in this window opens as a peek). The panel's stage rows and
  relay header show the ID as a chip (click copies it); a remote project's IDs carry its machine (`box/t1k6`).
- **Handoff viewer** pane: tabs Handoff · State · T-xxx · Decisions, the file as markdown.
- **Setup wizard** (`ai-relay-kit-guide`, dialog 640 × 640, opened by the panel's card): header "Set up AI Relay",
  "n of 7 done" and the project; left, the seven `relay guide` steps with a state icon (ok check in ansi2, to do in
  ansi3, info, skipped); right, the selected step's title, state pill, detail and one action: open a page or document,
  copy a command, run a read-only check (its output below), a setting (choice buttons or a text field, **Preview
  change**, then the diff with **Apply** / **Cancel**), or **Make sample and open Start**. Re-check and Close below.
- **Drawer** (optional floating block): relay icon, stage number and pulsing dot; slides out the stage line
  with Pause/Stop.

## How it behaves

- Panel follows the focused space: finds the nearest folder upward with `.ai/STATE.md`, watches `.ai/`, and
  re-reads every 10 s. A relay is live while `.ai/relay/status.json` has a heartbeat under 60 s old.
- Keys (in `keys.json`): Ctrl+Alt+R launcher, Ctrl+Alt+A commands, Ctrl+Alt+P focuses the panel (then 1/2/3,
  R, H, V, A, Esc), Ctrl+Alt+H handoff viewer, Ctrl+Alt+T terminals and their IDs
  (`mod.open:ai-relay-kit-terminals`, a popup mod of its own, so it works in any layout; Herdr's own picker shows
  no IDs and is not edited).
- Setup: on start the panel runs `setup.ps1 -Action detect`; if the kit isn't installed it shows setup.
  Each button runs one action, then detects again. Nothing happens without a click.
- Start relay opens tab "AI Relay" running `powershell -File ~/.agents/protocol/ai-relay.ps1 -Folder … -Goal …
  -Stages … -Loop … -MaxRounds … -Effort … -Model … -Team … [-Quality …]` in the project's space (or a new space).
- Pause/Stop write `.ai/relay/PAUSE` / `STOP` through `cmd`.
- Setup card (only once the relay files are installed): on start, and on Re-check, never on a timer, the panel runs
  `ai-relay.ps1 -Guide -Json -Folder …`. A "to do" step among agents, plans or sample shows "Set up AI Relay (n of 7
  done)" with Open and Dismiss (shared, for good); a failed or unreadable answer shows "couldn't check" with Re-check.
  Settings go through `-ConfigCmd set … -Json` (dry run; `-Yes` only on Apply). The sample button dot-sources
  `relay-guide.ps1` to make the project, then opens the Start dialog with `props.preset` filled in.
- The "Needs you" box and the card's arrow open the relay's own tab (`relayTerminal` in status.json, else the
  space's "AI Relay" tab). A stage that had leftovers stopped after it (`cleaned`) shows ⌫ in ansi3 and lists
  them in its tooltip. When status.json has `error`, the relay card shows a red "Stopped by an error: …" box
  (blocked color wash; click = relay tab).
- The dialog's "Run unattended (overnight)" box (ansi3 when on, never remembered) adds `-Overnight` and shows a
  warning line: no questions, all agent permissions skipped, own git branch, pre-flight in the AI Relay tab; below it
  "Run until" (A time + a time input | Until done) and, for Queue, "Cycles" (1/2/3/5/10/No limit), passed as
  `-Until` / `-MaxCycles`.
- Relay card while live: an ansi4 "Make overnight" button (or "Limits" on an overnight relay) opens the
  `ai-relay-kit-overnight` dialog (520 × 500, scrolling body: Run until, Cycles, Quality as "Default (now: <level>)" /
  Standard / High / Max, a summary line, Cancel / Make overnight | Update limits), which runs `ai-relay.ps1
  -MakeOvernight -Folder … -Until … -MaxCycles …` and, only when a level was picked, then `-SwitchQuality <level>
  -SwitchScope run -Folder …`. A call that fails stays on screen with its reason. An overnight relay shows an
  ansi4 pill "Overnight · until 07:00 · 1/3 cycles" with branch and limits in its tooltip.

## Built from

- Mods: `ai-relay-kit` (main.js, setup.js, lib.js, icons/, payload/), `ai-relay-kit-launcher`,
  `ai-relay-kit-commands`, `ai-relay-kit-handoff`, `ai-relay-kit-drawer`, `ai-relay-kit-overnight`,
  `ai-relay-kit-terminals`, `ai-relay-kit-guide`; each has a copy of lib.js.
- `herdr`: spaces, panes, terminals, agents, focused, keys, layout, theme, settings, window, shared/setShared,
  readTextFile, watchFolder, exec, run (`tab.new`, `space.new`, `pane.split`, `pane.focus`, `terminal.peek`,
  `mod.open`, `layout.show`, `layout.resize`), openOverlay via `mod.open`, closeOverlay, pickFolder, nextCommand,
  home, appHome, checking.
- Programs: `powershell` (setup.ps1, ai-relay.ps1, tools/model-report.ps1), `hc send` (review request), `cmd` (control files),
  `rundll32 url.dll,FileProtocolHandler` (open an install page).
- Setup's install links (official pages, checked 2026-11-24): Claude Code `https://code.claude.com/docs/en/setup`,
  Codex CLI `https://github.com/openai/codex`, Antigravity CLI `https://antigravity.google/download`, Herdr app and
  herdr-core `https://herdr.dev/download/`, Git `https://git-scm.com/install/`. Setup only opens them; it never
  downloads or runs an installer.
- Engine options it relies on (relay-defaults.json): `codexApproveForMe` (Codex `--approve-for-me`) and
  `codexWindowsSandbox` (default `"mxc"` -> `-c windows.sandbox=mxc`; `"none"` leaves the flag out).
- Shipped program icons `icons/claude.svg`, `icons/codex.svg`, `icons/antigravity.svg`; the kit's own icons.

## Watch out

- Never pass null/undefined to `.child()`: the whole panel fails to render. Use `.when()` or an empty `div()`.
- Mods can't import across folders: edit `mods/ai-relay-kit/lib.js`, run `tools/sync-lib.ps1`.
- Herdr drops backslashes inside spaced arguments: the launcher passes paths with forward slashes.
- `herdr-app check` renders only the first state; `tests/check-setup-render.ps1` covers the setup screen and a
  project view with awkward relay data.
- Windows only (PowerShell engine). Usage windows can be missing from Claude's report: show a dash.
- `"place": "right"` docks the panel when Herdr starts with the folder present; a folder added while the
  first-run Welcome dialog is open docks on the next start.

## Done when

- `herdr-app check` passes for all seven mods; `tests/check-setup-render.ps1` passes.
- `tests/test-setup.ps1` passes (the seven mods copied into a temp Herdr home; install, protocol ×3, PATH,
  programs, remove against a temp user home). `tools/check-all.ps1` runs everything.
- In Herdr: the panel shows setup on a machine without `~/.agents/protocol/.ai-relay-kit.json`, every step
  turns to a green pill after its click, and Ctrl+Alt+R starts a relay that opens an "AI Relay" tab.
