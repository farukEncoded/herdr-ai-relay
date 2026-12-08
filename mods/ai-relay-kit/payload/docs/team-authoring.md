# Writing a team pack

How to make a team another person can install and trust. The five-minute version is in `docs/teams.md` ("Add your own
team in 5 minutes"); what every team must do is in `docs/team-protocol.md`.

## What is in a pack

```
myteam\
  team.json     the roles, and what the team says about itself
  CHARTER.md    rules the agents read before each stage
  GUIDE.md      for the person: when to use the team, what they do
  skills\       optional: skills the roles use
```

`relay team new myteam` makes the folder; `relay team validate myteam` says what is still wrong. `team.json` fields are
listed in `docs/teams.md` ("team.json"); `requires` and the version fields are explained below;
`teams\team.schema.json` gives editors completion.

## Jobs, by kind

A role's `job` is what its agent reads first. Say what it makes, what it must not do, and when it is done.

| kind | write in the job |
|---|---|
| `plan` | what to write into the task file: goal, inputs, acceptance criteria a check role can test. No production work |
| `build` | what to deliver and where; "follow the task file; note deviations in its Notes" |
| `check` | how to test (commands, looks, numbers); "report, do not fix" |
| `judge` | what must be true to approve; what the person decides, not the team |

## CHARTER.md and GUIDE.md

`CHARTER.md` (for the agents) has the headings Purpose, Deliverables, Definition of done, Inputs, Outputs, Sign-off
gates, Never without a human, Handoffs to other teams. `GUIDE.md` (for the person) has, in this order: When to use this
team, Before you start, Starting a relay, Your part, The team's part, What happens, step by step, Where you are needed,
When to step in, In the morning, Troubleshooting.

## Skills and a studio

`skills` names folders under `skills\`, each with a `SKILL.md`; `relay team install <name>` copies them to the agents'
skill folders. A team that works in a folder with its own tools declares a `studio` (`docs/teams.md`);
`relay team install <name> -Studio <folder>` sets it up.

## What the team needs: `requires`

So that a person learns before a run, not during it, that a program or a key is missing.

```json
"requires": {
  "tools": [
    { "name": "ffmpeg", "exe": "ffmpeg", "versionArg": "-version", "install": { "windows": "winget:Gyan.FFmpeg" } },
    { "name": "node", "exe": "node", "min": "18.0", "manual": "Node.js LTS from nodejs.org" },
    { "name": "hyperframes", "npm": "hyperframes", "install": { "any": "npm:hyperframes" } },
    { "name": "faster-whisper", "pip": "faster-whisper", "optional": true, "manual": "python -m pip install faster-whisper" }
  ],
  "env": [ { "name": "CARTESIA_API_KEY", "optional": true, "why": "AI voice" } ],
  "agents": [],
  "os": []
}
```

- A **tool** has a `name` and exactly one of `exe` (a program on PATH: a name, no path, no extension but `.exe`), `npm`
  (a global package) or `pip` (a package of the `python` on PATH). `versionArg` (only with `exe`) is one of `--version`
  (default), `-version`, `version`, `-v`, `-V`, `--help`. `min` is `"x.y"` or `"x.y.z"`. `optional: true` never fails
  the check.
- `install` is `{ "windows" | "linux" | "mac" | "any": "<manager>:<package id>" }` with `winget`, `scoop`, `choco`,
  `npm`, `pipx`, `pip`, `apt` or `brew`. The relay writes the command from it. `manual` is one line of words instead.
- An **env** item is a variable *name* (and `where`: `env`, `.env` or `any`, the default). The check only looks whether
  it is set or has a value in the project's `.env`; it never reads or prints the value. Never put a key in a pack.
- `agents` (`claude`, `codex`, `antigravity`, `opencode`) and `os` (`windows`, `linux`, `mac`): only when the team
  cannot work without them. Without them the relay already falls back to another agent.
- An unknown key anywhere inside `requires` is an error: a misspelt name must not switch a requirement off.

## Check a computer

```powershell
relay team check myteam          # exit 1 when something required is missing
relay team check                 # the run team and the teams of this project's open tasks
relay team check myteam -Json
```

It installs nothing. Statuses: `ok`, `MISSING`, `TOO OLD`, `unknown` (found, but its version could not be read; not a
failure) and `INVALID` (the pack's own mistake; never looked for). `-Json` prints
`{ team, packVersion, protocol, ok, items: [ { kind, name, required, status, have, min, fix, note } ] }` (an array
when several teams; `status` is `ok`, `missing`, `too-old`, `unknown` or `invalid`; `error` is added when the relay
cannot use the pack).
When a role list in `relay-defaults.json` hides a pack of the same name, the check names the hidden pack and skips its
requirements. JSON output for that team includes `"hiddenBy":"relay-defaults.json"`.

A relay makes the same check before it starts work (`teamCheck` in `docs/config.md`).

## What `validate` refuses in the folder

- a file over 1 MB, or a pack over 5 MB;
- programs (`.exe .dll .bat .cmd .com .msi .scr .so .dylib .jar .vbs`); name them under `requires` instead;
- `.env` and `.env.*` (not `.env.example`), `*.pem`, `*.key`, `id_rsa*`, `*.pfx`, `*.p12`, and text that looks like a
  key, token or password;
- symbolic links and junctions;
- a `.ps1` that is not plain ASCII (Windows PowerShell 5.1 misreads it).

`.git`, `__pycache__` and `node_modules` are only mentioned: an install leaves them out.

## Versions

- `version` is the pack's own, `major.minor.patch`. Raise the **major** when an installed project may have to change
  something: a role removed or renamed, a role's kind changed, a capability of `provides` or an item of `inputs` or
  `outputs` removed or changed, `engines` or `protocol` raised. The **minor** for something new that nobody has to
  use: an optional role, a skill, a capability. The **patch** for wording and fixes that change no behaviour.
- `engines.relay` says which relays can run it: `>=0.6.0`, `~1.2.0`, `1.x`, `*`, `>=1.0.0 <2.0.0`,
  `<0.5.0 || >=0.6.0`. **A caret on a 0.x version pins the minor**: `^0.6.0` refuses 0.7.0. Use `>=0.6.0` until the
  relay is at 1.0. `relay --version` prints the relay's version.
- `license` (an SPDX name; `LicenseRef-Private` = not open), `repository`, `homepage`, `authors`, `keywords` say where
  the pack comes from.

**A pack is instructions to agents.** Read one you got from someone else before you use it.
