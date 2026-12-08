# Notifications: a toast for what needs you, a digest for the rest

The relay writes one line per event to `usage/notify.jsonl` (shared by every relay on this computer and the daily
supervisor). The AI Project panel reads it and shows toasts, whichever project the panel shows.

## What you see

- **Something needs you** (a stage asks a question or shows a menu, an agent does not take a message the relay sends
  it, a task is blocked, a quota ran out with nobody to take over, no allowed agent is free, a stage is stuck, a stage
  still stops on a temporary error after the relay's retries, key `stage-5\|transient`, or your own session stops on
  one): a toast for each. A click goes to the stage's tab.
- **Errors** (level `error`): a toast that stays until you close it, whatever else the line is.
- **Everything else** (another model or agent, a takeover, a stage on another agent, a stage restarted after a
  reboot, a finished relay or queue): no toast at once. They are collected into one digest, "3 updates" with the first three titles, at most every
  30 minutes. A finished relay or queue shows the digest right away, with its own line first.
- **The recent list**: the last 50 lines, newest first. Click the digest, or the list button in the panel's header
  (its number is what arrived since you last opened it). A row goes to the stage's tab.
- A line without a kind (a relay started before this version, the supervisor) is a toast, as before.
- A line older than 15 minutes when the panel first sees it is not toasted; it is in the list.

## When the relay waits for you

Inside Herdr the relay reports its own state, so `hc ls`, the Herdr sidebar and the Herdr phone app show the **AI Relay**
tab as `working` while stages run, `blocked` while it waits for you, and `done` once the run has ended (finished,
stopped or an error). To answer, open that tab (from the phone too) and type there.

It shows `blocked`, and writes one needs-you notice, for each of these:

| The wait | `key` after the project | Where you answer |
|---|---|---|
| a stage hit its time limit (`[w]ait / [n]ext / [q]uit`) | `stage-5\|time-limit` | the AI Relay tab |
| a stage waited too long for quota | `stage-5\|quota-question` | the AI Relay tab |
| start a fix round? | `T-007\|fix-round-1` (no task in a plain run: `\|fix-round-1`) | the AI Relay tab |
| approve the task queue | `queue\|approve` | the AI Relay tab |
| a task was not approved (`[n]ext / [q]uit`) | `T-007\|not-approved` | the AI Relay tab |
| the approval hold (`-PauseOnUnapproved`) | `T-007\|approval` | the task file, then **Resume** |
| a queue paused on a blocked task | `T-007\|blocked` (the task's own notice, not a second one) | do it, then **Resume** |
| the overnight pre-flight | `preflight` | the AI Relay tab |
| your own session ("me" roles) has a question | `stage-5\|own-session` | your agent's tab |
| the relay stopped by an error (level `error`, state `done`) | `relay\|error` | read the reason, start it again |

The same wait with the same text is told once per run; the tab shows `blocked` every time. An overnight run asks
nothing, so it shows `blocked` only where it really waits for a person.

A stage agent's own question or menu, a stuck stage, a quota wait nobody can take over and "no allowed agent is free"
notify as above too, but leave the AI Relay tab's state alone: the relay itself asks nothing there. Your own **Pause**
keeps the last state. A relay whose process is killed can't report again, so its tab may still say `working`; the
panel shows such a relay as not responding.

## After a reboot or core restart

A run that comes back (see teams.md, "Reboots and restarts") sends one **info** notice, `<project>: relay resumed`,
with how long it was down and what happened to the stage that was running. A run that can't be resumed ends and sends
one **needs-you** notice with the reason (key `run|resume-failed`).

## Settings

In `relay-defaults.json` (both optional; the panel reads the file every 10 seconds):

```json
"notifications": { "digestMinutes": 30, "quiet": false }
```

```powershell
relay config set notifications.digestMinutes 10    # 0 = a digest as soon as something arrives
relay config set notifications.quiet true          # only what needs you, and errors; the list still fills
```

## The lines

```json
{"id":"0f3a...","at":"2026-01-09T23:41:30+01:00","project":"alpha","title":"alpha: stage 5 waits for you",
 "body":"The tester (codex) asks a question in its tab.","level":"info","terminal":"t7",
 "kind":"needs-you","key":"alpha|stage-5|question"}
```

`kind` is `needs-you` or `info`. A `needs-you` line has a `key` (project and what it is about); one relay run writes
the same key with the same text once. `level` (`info`, `success`, `warning`, `error`) is the toast's colour. Programs
that add lines may leave `kind` out.

## Tests

```powershell
powershell -ExecutionPolicy Bypass -File tests\relay-notify.tests.ps1   # the lines the relay writes
powershell -ExecutionPolicy Bypass -File tests\relay-herdr.tests.ps1    # the tab's state and every wait for you
```
