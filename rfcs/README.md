# RFCs

A pull request is enough for most changes. A change that decides something for **everyone's agents, saved files or
teams** needs an RFC first, so the idea gets a week of comments before anyone writes the code.

## When you need one

Write an RFC before the code when the change:

- edits `AI-PROTOCOL.md` (it is copied into every agent's global rules), or the protocol's file formats (`.ai/`
  files, task files, the relay's marker and status files);
- changes the **team schema** (`team.schema.json`, what a `team.json` may say) or how packs are found and loaded;
- **removes or changes** a `relay-defaults.json` or `relay config` key, a command, a flag, or a file a user already
  has (adding an optional key with a safe default needs no RFC);
- changes what the relay may do without a click or a question: permission-skip flags, WIP commits, what it commits
  or syncs to another machine, what a remote machine may run;
- anything else a maintainer asks for on the issue ("please write an RFC").

Bug fixes, new tests, docs, UI polish and new options that change nothing for existing users do not.

## Steps

1. **Issue first.** Open a feature request and say you plan an RFC. A maintainer answers whether one is needed.
2. **RFC pull request.** Copy `0000-template.md` to `rfcs/0000-short-name.md` (keep `0000`; the number is given at
   merge), fill in every section, and open a pull request that adds only that file.
3. **Comment window: 7 days** from the day the pull request is ready for review. Anyone may comment. Change the
   text in answer to what you learn; a big change restarts the 7 days.
4. **Decision.** A maintainer merges (accepted), closes (declined, with the reason written down) or asks for more.
   On merge the file gets the next free number and the status `accepted`.
5. **Build.** The implementation pull requests link the RFC. If the design changes while building, change the RFC in
   the same pull request.

An accepted RFC is a promise about direction, not a guarantee the maintainers will write the code: you are welcome
to.

## Status words

`draft` (in review) · `accepted` · `declined` · `implemented` (the release that shipped it) · `superseded by NNNN`.
