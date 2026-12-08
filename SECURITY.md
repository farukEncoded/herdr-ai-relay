# Security policy

## Report a vulnerability

Use GitHub's private vulnerability reporting: **Security tab > Report a vulnerability** on this repository
(<https://github.com/farukEncoded/herdr-ai-relay/security/advisories/new>). Only the maintainers see the report.
Please do not open a public issue or pull request for a vulnerability, and do not post exploit details anywhere
public before a fix is out.

Say what you did, what happened, which version (CHANGELOG, or `$KitVersion` in `setup.ps1`), and your Windows,
Herdr and agent versions. A short reproduction beats a long description.

## What counts

The relay starts coding agents, often unattended, with the user's accounts and files within reach. These are
security problems here:

- **Prompt injection through a pack or a task**: a team pack (`CHARTER.md`, `GUIDE.md`, skills, `team.json`), an
  `org.md`, a template or a task file that makes an agent do something its user did not ask for, or hides what it
  asks from the person who installs it.
- **Secrets in commits**: the relay's work-in-progress commits, a lane or machine sync, a report or a log taking
  in `.env` files, keys, tokens or credentials, or leaving them where they get published.
- **Permission skips beyond the user's choice**: an agent started with its skip-permissions flag outside
  Overnight mode or a project the user did not list; a stop (`STOP`, `PAUSE`, Ctrl+C) that does not stop.
- **Setup changing things it should not**: `setup.ps1` or a mod changing, deleting or reading files outside what it
  records and can undo, running a downloaded program, or acting without a click.
- **Remote machines**: a command outside the allow list running on a machine, or a stage's work or credentials
  going somewhere the user did not set up.
- **The checks themselves**: a way around the privacy, DCO or action-pin checks that lets private data or an
  unpinned dependency into the repository.

Not in scope here (please report them to their own projects): bugs in Herdr, Claude Code, Codex, Antigravity or
OpenCode themselves; what a model decides to do inside its own sandbox rules; a user's own configuration.

## What to expect

| Step | Target |
|---|---|
| We confirm we received your report | within 5 days |
| We tell you whether we think it is a vulnerability | within 14 days |
| A fix, or a clear plan and date | within 90 days (sooner for high severity) |

You are credited in the CHANGELOG and the advisory unless you prefer not to be. This is a volunteer project: if a
date slips we say so in the report thread.

## Supported versions

Only the latest release, and `main`, get fixes. Update through the panel's update offer, or add the mod again.
