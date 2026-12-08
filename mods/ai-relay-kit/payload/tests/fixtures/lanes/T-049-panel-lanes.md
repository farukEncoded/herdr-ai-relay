# T-049 Parallel lanes, part 4: the AI Project panel shows which lane each stage runs in - status: planned
Labels: kind=ui, size=S, risk=low
Depends: T-047
Decision: D-077 (Approach 8 of old T-042), D-080. Read first: ~/.config/herdr-app/mods/ai-project (lib.js, main.js;
edit ai-project's lib.js, then its sync-lib.cmd), tests/panel-queue.tests.mjs, status.json stage rows (`lane`, T-047).

## Files
~/.config/herdr-app/mods/ai-project/lib.js and main.js (or the file that draws stage rows), sync-lib.cmd output in the
other mods, tests/panel-queue.tests.mjs (extend) or tests/panel-lanes.tests.mjs (new), kit via kit-sync.
Do not touch: AI-PROTOCOL.md, subscriptions.json, untracked *.html and *.bak files, Herdr's own picker.
