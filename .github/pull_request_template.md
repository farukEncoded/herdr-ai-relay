## What and why

<!-- What changes, and why. One topic per pull request. -->

Closes #<!-- issue number -->  ·  RFC: <!-- rfcs/NNNN-name.md, if the change needs one (see CONTRIBUTING.md, "RFCs") -->

## Checklist

- [ ] `tools\check-all.ps1` is green, and `tools\ci-suites.ps1 -Isolate` too (paste the last lines below)
- [ ] Tested under Windows PowerShell 5.1 (the relay runs in it); scripts are ASCII
- [ ] Old configs still work: `relay-defaults.json`, `team.json`, queue and task files from the last release load unchanged
      (or the change is listed in the CHANGELOG with a warning first)
- [ ] Docs updated (`README.md`, `docs/`, `RECIPE.md`) when behaviour changes
- [ ] `CHANGELOG.md`: one line under "Unreleased"
- [ ] No personal data: no user names, home paths, e-mail addresses, project names or tokens in code, docs or screenshots
- [ ] Live Herdr checks done, and listed here (or "none needed"):
- [ ] Commits are signed off (`git commit -s`): I agree to the Developer Certificate of Origin (CONTRIBUTING.md)

AI-assisted: <!-- no | yes, with <agent and model> -->  (welcome, with the same checks; please say so)

## Check output

```
```
