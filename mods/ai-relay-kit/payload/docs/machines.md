# Other machines: a VPS that can take relay work (T-043, T-050, D-077, D-080, D-089)

Herdr can reach a second computer over ssh (`hc machine add`). This page is how to get one ready for the relay
(the user's Hostinger VPS, say), what `relay machine check` looks at, how a lane or a tester stage then runs there, and
what travels and what never does.

**Without the `machines` setting nothing changes: every relay runs as before.** With it, a stage of a role you listed (or
a whole lane) runs its agent on the machine, and its commits come back here (see *Stages on a machine* below).

## What you type

```powershell
relay machine list                     # the machines in the setting, and whether Herdr knows each
relay machine check vps                # is "vps" ready? read-only; what is missing comes as numbered steps
relay machine check vps -Folder C:\proj  # also: is its clone of this project the same repository?
relay machine check vps -Json          # the same, as JSON (the panel will read this)
```

`check` without a name uses the one machine in the setting. Run it from a project folder, or pass `-Folder`, and it
compares the machine's clone with this project's `origin`.

**Exit codes** of `relay machine check`: `0` ready; `1` wrong usage; `2` it answers, but something required is missing
(the steps say what); `3` it cannot be asked: not added to Herdr, needs a login again, did not answer, or `hc` is not
installed or not running. `relay machine list` is `0` also when Herdr has no machines (`hc machine ls` is empty on a
PC that never added one).

## Set up a fresh Ubuntu VPS (a checklist, once)

1. **herdr-core on the VPS.** Install `hc` there as the Herdr page tells you for Linux. On Linux with systemd, `hc`
   tries to turn on *lingering* so its terminals keep running after you log out. If `hc machine ls` later shows
   `! stops at logout`, run the `sudo loginctl enable-linger <user>` line it prints, once, on the VPS.
2. **ssh from this PC.** Be able to `ssh <user>@<host>` with a key (not a password you type each time). The relay never
   touches your ssh config or keys; that is yours.
3. **Add it to Herdr from this PC:** `hc machine add <ssh target> --name vps`. A machine that says `needs_login`
   reconnects with `hc machine login vps`; type the password or code yourself.
4. **Claude Code on the VPS, logged in by you.** Open a terminal on the machine (`hc run --on vps` or ssh), install
   Claude Code and run `claude` once to log in. The relay never reads, copies or sends a login. It uses your **same
   Claude quota**: a lane on the VPS uses it as fast as one here. Codex is optional; install it the same way if you
   want it there.
5. **git and node.** `sudo apt install git`; node 20 or newer (your usual way: nodesource, nvm). `pwsh` (PowerShell 7)
   is needed only for roles whose tools are PowerShell scripts (the video team's), not to run an agent.
   For video later: `ffmpeg` and Chrome (for HyperFrames). Not needed for code work.
6. **The project's own clone** on the VPS: `git clone <the project's remote> /home/you/projects/app`. Use a remote the
   VPS can read with its own ssh key or an https URL. Then tell the relay about it (below).
7. **Check:** `relay machine check vps -Folder <this project>`; follow its numbered steps until it says *ready*.

## The `machines` setting

A list in `relay-defaults.json`, changed the safe way (`relay config set`, diff, yes, backup; docs/config.md). JSON goes
in a file because a list does not survive the command line:

```json
[ { "name": "vps", "may": "lanes", "maxLanes": 2, "repoPath": "/home/you/projects/app" } ]
```

```powershell
relay config set machines -ValueFile machines.json
relay config validate
```

| Field | Meaning |
|---|---|
| `name` | the name in `hc machine ls` (letters, digits, `.` `_` `-`) |
| `may` | `lanes` (whole tasks, as with `-Lanes`) or `roles` (only the roles in `roles`). Default `lanes` |
| `roles` | with `may` `roles`: the roles it takes, e.g. `["tester"]`. Ignored (with a warning) beside `lanes` |
| `maxLanes` | 1 to 8; how many lanes it may run. The check wants 1 GB of free RAM for the machine and 1 GB per lane |
| `repoPath` | its own clone of the project, as a full path on the machine (`~` is not expanded) |

`relay config validate` checks the shape. A `name` that `hc machine ls` does not list yet is a **warning**, not an error:
you may add the setting first and the machine later. Old settings files without `machines` pass as they did.

## What `relay machine check` looks at

Everything goes through `hc exec --on <name>` and is a fixed list of read-only questions: it installs nothing, writes
nothing, reads no token, key or login file, and never starts a shell on the machine.

| Item | How | Needed |
|---|---|---|
| it answers | `uname -sm` | yes (else exit 3) |
| git | `git --version` | yes |
| Claude Code | `claude --version` | yes |
| Codex | `codex --version` | no |
| node | `node --version` | yes |
| PowerShell 7 | `pwsh --version` | no |
| free disk | `df -Pk` where the clone is (else the home folder): at least 5 GB | yes |
| free RAM | `free -m`: 1 GB + 1 GB per lane (`maxLanes`, else 1) | yes |
| the clone | `git -C <repoPath> rev-parse --is-inside-work-tree`, and its `origin` the same as this project's | yes (when listed) |

A git remote is compared and shown as `host/path` only: any `user:password@` part is dropped before it is printed, so a
token in a remote never reaches the screen, a log or the JSON. Each missing item comes with the step that fixes it.

## Stages on a machine (T-050, D-089)

**The relay stays on this PC.** Only a stage's agent (Claude or Codex) runs on the machine. Before such a stage the
branch you are on goes out as a **git bundle** into a worktree of the machine's own clone (`<repoPath>-relay/<name>`, on a
branch `relay/<name>`); the agent works there; after its `.done` marker, its new commits come back as a bundle and
fast-forward your branch. Verdicts, fix rounds, merges, reports and the panel read local files exactly as before.
`<name>` is new for every use (D-090): a lane's is its own branch here without `relay/` (`lane-<k>-<task>-<date-time>`),
a run's is `run-<run id>`. The stages of that lane or run (fix rounds too) share it; a later task or run never finds an
earlier one's markers or refs there.

**Which stages go.** `may: roles`: a stage whose role (its name, or its kind: plan, build, check, judge) is in `roles`.
`may: lanes`: whole lanes, when you run with `-Lanes N` (every stage of that lane runs there; `maxLanes` is how many lanes
the machine takes, and this PC's free-memory check is not applied to them). A machine takes a stage only if its
run-start check passed; if not, one line at the start says why and the run uses this PC. Antigravity and OpenCode
stages always run here.

**What travels.** Commits (the bundle: tracked files only, `.gitignore` honoured). Besides that, small text files the
stage needs that are not in git: the shared protocol (as `.ai/relay/protocol.md`, since the machine has no global
rules), the team's charter and org rules (`.ai/relay/charter.md`, `org.md`), a lane's handoff note. They are written by
`hc file write`; large files go in 4 MiB pieces and are checked by `git hash-object` at both ends (hc stops at 8 MiB).
Before them the relay writes `.ai/relay/.gitignore` = `*` there (as it does here), and again before it commits a stage's
leftovers: a clone has no such file, and without it the relay's own files would be committed and come back.

**What never travels.** `.env` files, keys, tokens, `~/.claude`, `~/.codex`, ssh keys, anything git-ignored. A file
whose *name* looks like a secret anywhere in the commits being sent (`.env`, `*.pem`, `id_rsa`...; also one that was
added and removed again inside them, since the bundle holds every commit) stops that stage's sync: it runs on this PC
and the relay says why. The relay never reads or sends a login; the agent there uses the login you made by hand (step 4
above). A message that names a path of this PC (a drive letter) cannot be read there, so such a stage runs here too.

**On the way back** the stage's uncommitted leftovers on the machine are listed file by file (a new folder too) and
committed there unless a *name* looks like a secret: then none of them is committed, they stay on the machine and the
stage's note says which. This check is by name only; a WIP commit on this PC also looks inside files (D-039).

**Never on a machine:** the video team and any team pack with a `studio` folder (D-053: private footage never leaves this
PC). Those stages run here even if a machine says it may take the role.

**A second allow list.** The relay puts only these questions to a machine: `git` (status, worktree add/remove, bundle,
fetch into its own `refs/relay/` refs, commit in its own worktree), `dd`, `rm -f` inside `<repoPath>/.git/relay-tmp/` or
of the stage's own marker (`.ai/relay/stage-<n>.done`, cleared before the stage starts), and `hc run` for the agent.
Never a shell (`sh -c`). A command outside the list stops before `hc` is called. `tests/relay-remote.tests.ps1` pins
the shapes.

**The machine goes away.** Before a stage: the stage runs on this PC. During a stage: the agent keeps running on the
machine; the relay waits (this counts against `quotaWaitMaxMinutes`, not the stage's time limit), tells you once, and
carries on when the machine answers. Past the limit the stage is ended `abandoned` with a note saying where its work is.

**When its work cannot come back** (the machine stayed away, a bundle failed, the branch here moved on): nothing is
lost. The note names the machine, the worktree and the commit sent. By hand:

```
hc exec --on vps -- git -C <worktree> bundle create <file> relay/<name> ^<commit sent>
```

then fetch that bundle on this PC, or just read the worktree with `hc exec --on vps -- git -C <worktree> log`. The relay
removes its worktrees on the machine at the end of a run (a lane's with the lane), never with `--force`: a worktree with
uncommitted work is kept and said.

**Limits (today).** A stage on a machine waits out a quota limit; it is not handed to another agent (T-053).
`relay machine check` needs `free` and `df`, which a Windows machine does not have. A machine is not a place for the
video team. The first stage on a machine sends the whole branch; later ones only what is new.

### Try it with a throwaway machine

`tests/fixtures/remote/standin-check.ps1` runs the real path against a second scratch Herdr core on this PC (a stand-in
machine; `hc machine add --via ... --temp`) in its own folder, never touching your own `hc machine` list, ssh config or
keys. It is a by-hand check, not part of the suites.

### By hand on the real VPS (once)

1. Steps 1 to 7 of the checklist above; `relay machine check vps -Folder <this project>` says *ready*.
2. Put `{ "name": "vps", "may": "roles", "roles": ["tester"], "repoPath": "/home/you/projects/app" }` in a file and run
   `relay config set machines -ValueFile machines.json`.
3. Start a relay on a small task. The tester stage's tab line says `runs on machine vps`; `relay` status and the run
   report show a *machine* line. Watch it in the panel or with `hc ls`.
4. Cut the VPS's network on purpose once: the relay says the machine is unreachable, waits, and carries on when it
   answers again.

## Cost

The VPS adds CPU, RAM and always-on time. It adds **no quota**: Claude stages there draw on the same plan as stages on
this PC, and `lanesSpread`/the plan checks see them as one pool. The VPS's own monthly price is yours.

## Not yet tested live

`hc machine ls` is empty on the PC this was built on, so the real check against a VPS is your by-hand step after
`hc machine add`: `relay machine check vps`. If a line looks wrong, send it to the relay's owner with the `-Json` output.
