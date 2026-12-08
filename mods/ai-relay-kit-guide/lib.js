// Shared helpers for the AI Relay Kit mods (ai-relay-kit = the panel, -launcher, -commands,
// -handoff, -drawer, -overnight, -terminals, -guide). Mods can't import across folders, so this file is copied into each of
// them. EDIT ONLY mods/ai-relay-kit/lib.js, then run tools/sync-lib.ps1 (in the kit's repo).
// Nothing here is tied to one machine: paths come from home() / appHome() at run time.

import { svg, image, div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { spaces, panes, agents, focused, keys, layout, readTextFile, exec, run, home, appHome, theme, shared, setShared, settings, window as win } from "herdr";

// The kit's mods. Renamed on a clash? Change the names here, then run tools/sync-lib.ps1.
export const MOD = {
  panel: "ai-relay-kit", launcher: "ai-relay-kit-launcher", commands: "ai-relay-kit-commands",
  handoff: "ai-relay-kit-handoff", drawer: "ai-relay-kit-drawer", overnight: "ai-relay-kit-overnight",
  terminals: "ai-relay-kit-terminals", guide: "ai-relay-kit-guide",
};
export const ICONS = `mods/${MOD.panel}/icons`;
// Shared-state keys (prefixed so they never meet another mod's).
export const SHARED_FOCUS = "ai-relay-kit.panel.focus";
export const SHARED_SETUP = "ai-relay-kit.setup.changed";

// Where things live on this machine, from the home folder at run time.
export const protocolDir = () => join(home(), ".agents", "protocol");
// A file under the protocol folder (the live mods' name for it; the selection tuner and Antigravity quota use it).
const protoFile = (...p) => join(protocolDir(), ...p);
export const relayPs1 = () => join(protocolDir(), "ai-relay.ps1");
export const planUsagePath = () => join(protocolDir(), "usage", "plan.json");
export const relayDefaultsPath = () => join(protocolDir(), "relay-defaults.json");
// The quota planner's view (reserve, safe-until, outages, OpenRouter budget), relay notifications, the model report.
export const outlookPath = () => join(protocolDir(), "usage", "outlook.json");
export const notifyPath = () => join(protocolDir(), "usage", "notify.jsonl");
export const modelReportPath = () => join(protocolDir(), "usage", "model-report.html");
export const modelReportJsonPath = () => join(protocolDir(), "usage", "model-report.json");
export const modelReportPs1 = () => join(protocolDir(), "tools", "model-report.ps1");
export const modelStatsPath = () => join(protocolDir(), "usage", "model-stats.jsonl");
// The model scout: leaderboard per role, proposals waiting for you, the ledger of changes.
export const scoutPath = () => join(protocolDir(), "usage", "model-scout.json");
export const scoutMjs = () => join(protocolDir(), "tools", "model-scout.mjs");
export async function runScout(extra = []) { await exec("node", [scoutMjs(), ...extra]).catch(() => null); }
// The selection tuner (D-035): scores per task kind, safe changes, proposals (Accept / Dismiss), ledger with rollback.
export const tuningPath = () => protoFile("usage", "selection-tuning.json");
export const tunerPs1 = () => protoFile("tools", "selection-tuner.ps1");
export async function runTuner(extra = []) {
  await exec("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", tunerPs1(), ...extra], { timeout: 120000 }).catch(() => null);
}
// The setup script ships inside the panel mod's folder (payload/), so it runs before anything is installed.
export const setupPs1 = () => join(appHome(), "mods", MOD.panel, "payload", "setup.ps1");

// The protocol agents. `run` is a fallback; programs.json's `run` wins (loadRuns).
export const AGENTS = {
  claude: { key: "claude", name: "Claude", icon: "icons/claude.svg", run: ["claude"], n: 1 },
  codex: { key: "codex", name: "Codex", icon: "icons/codex.svg", run: ["codex", "--no-daemon"], n: 2 },
  antigravity: { key: "antigravity", name: "Antigravity", icon: "icons/antigravity.svg", run: ["agy"], n: 3 },
  // OpenCode on OpenRouter models (optional); the relay picks its model per stage.
  opencode: { key: "opencode", name: "OpenCode", icon: "icons/opencode.svg", run: ["opencode"], n: 4, mono: true },
};
export const AGENT_KEYS = ["claude", "codex", "antigravity", "opencode"];
export const RELAY_ICON = `${ICONS}/relay.svg`;
// relay.svg's arrows are near-white: on a light theme use the copy with dark arrows.
export const relayIcon = () => (settings()?.dark === false ? `${ICONS}/relay-light.svg` : RELAY_ICON);

// Four calm, distinct hues, from the theme's terminal palette so they follow light and dark.
export const ROLES = ["planner", "executor", "tester", "reviewer"];
export const ROLE_COLOR = { planner: "ansi4", executor: "ansi6", tester: "ansi3", reviewer: "ansi5" };
// D-040: other teams' roles take their KIND's colour (plan / build / check / judge = the coding roles' colours).
export const KIND_COLOR = { plan: "ansi4", build: "ansi6", check: "ansi3", judge: "ansi5" };
export const roleColor = (role, t = theme(), kind = "") => t[ROLE_COLOR[role] ?? KIND_COLOR[kind]] ?? t.muted;
// A role's kind as ai-relay.ps1's Infer-RoleKind: explicit kind, judge flag, once flag, then the coding names.
export const KINDS = ["plan", "build", "check", "judge"];
export function inferKind(r) {
  const k = String(r?.kind ?? "").trim().toLowerCase();
  if (k) return k;
  if (r?.judge) return "judge";
  if (r?.once) return "plan";
  return { planner: "plan", executor: "build", tester: "check", reviewer: "judge" }[String(r?.role ?? "").toLowerCase()] ?? "";
}

// Reads programs.json once per copy so a changed `run` there is used here too.
export async function loadRuns(appHome) {
  try {
    const j = JSON.parse((await readTextFile(join(appHome, "programs.json"))) ?? "{}");
    for (const k of AGENT_KEYS) {
      const r = j?.programs?.[k]?.run;
      if (Array.isArray(r) && r.length) AGENTS[k].run = r;
    }
  } catch { /* keep the defaults */ }
}

// ---------- look ----------

// Never null: .child(null) makes the whole mod fail to render, so an unknown agent gets an empty box.
// A one-color icon (fill="currentColor", like OpenCode's) is drawn as svg in the theme's text color, else it is black.
export const agentIcon = (key, size = 14) => (!AGENTS[key] ? div().size(size).flex_none()
  : AGENTS[key].mono ? svg(AGENTS[key].icon).size(size).flex_none().text_color(theme().foreground)
  : image(AGENTS[key].icon).size(size).flex_none());
export const icon = (name, size = 14) => svg(`${ICONS}/${name}.svg`).size(size).flex_none();

// Which tool a protocol signature names: "codex-app/gpt-6" -> codex.
export function toolOf(sig) {
  const s = (sig ?? "").toLowerCase().trim();
  if (s.startsWith("claude")) return "claude";
  if (s.startsWith("codex") || s.startsWith("chatgpt")) return "codex";
  if (s.startsWith("antigravity") || s.startsWith("agy") || s.startsWith("gemini")) return "antigravity";
  if (s.startsWith("opencode")) return "opencode";
  return null;
}
// An agent's key from a word ("Codex", "agy", "claude-code").
export function agentKeyOf(word) {
  const s = (word ?? "").toLowerCase();
  if (s.includes("claude")) return "claude";
  if (s.includes("codex")) return "codex";
  if (s.includes("antigravity") || s === "agy" || s.includes("gemini")) return "antigravity";
  if (s.includes("opencode")) return "opencode";
  return null;
}

export function ago(ms) {
  const m = Math.floor(Math.max(0, ms) / 60000);
  if (m < 1) return "now";
  if (m < 60) return `${m}m`;
  const h = Math.floor(m / 60);
  return h < 24 ? `${h}h` : `${Math.floor(h / 24)}d`;
}
export function minutes(ms) {
  const m = Math.floor(Math.max(0, ms) / 60000);
  if (m < 60) return `${m} min`;
  return `${Math.floor(m / 60)} h ${m % 60} min`;
}

// "ctrl-alt-1" -> "Ctrl+Alt+1", only if that key is still bound (people rebind).
export function keyLabel(stroke) {
  if (!keys().some((k) => k.section === "global" && k.keys === stroke)) return "";
  const mac = win()?.platform === "macos";
  return stroke.split("-").map((p) => (p.length === 1 ? p.toUpperCase() : p[0].toUpperCase() + p.slice(1))).join(mac ? "" : "+");
}
// Terminal IDs. A remote terminal's address carries its machine ("box/t1k6"); a relay's status.json holds the
// bare ID of its own machine, so qualify it before showing or copying it here.
export const machineOf = (address) => { const i = String(address ?? "").indexOf("/"); return i > 0 ? String(address).slice(0, i) : null; };
export const qualifyId = (machine, id) => (machine && id && !String(id).includes("/") ? `${machine}/${id}` : String(id ?? ""));
// Ctrl+Alt+T: every live terminal with its ID (the terminals mod; works in any layout).
export function openTerminals() { run("mod.open", { name: MOD.terminals }); }
export const KEYS = {
  claude: "ctrl-alt-1", codex: "ctrl-alt-2", antigravity: "ctrl-alt-3",
  relay: "ctrl-alt-r", handoff: "ctrl-alt-h", panel: "ctrl-alt-p", commands: "ctrl-alt-a", terminals: "ctrl-alt-t",
};
export const tip = (text, k) => { const l = k ? keyLabel(KEYS[k] ?? k) : ""; return l ? `${text}  (${l})` : text; };

// A small icon button with a tooltip; `danger` tints it on hover.
export function iconButton(id, content, tooltip, action, opts = {}) {
  const t = theme();
  const size = opts.size ?? 28;
  return h_flex().id(id).size(size).flex_none().items_center().justify_center().rounded(7)
    .text_color(opts.color ?? t.muted).cursor_pointer()
    .when(Boolean(opts.border), (el) => el.border(1).border_color(t.border))
    .hover((s) => s.bg(t.hover).text_color(opts.danger ? t.blocked : t.foreground))
    .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
    .tooltip(tooltip).on_click(action).child(content ?? div());
}

// A pill: colored text on a faint wash of the same color.
export function pill(text, color, opts = {}) {
  return h_flex().flex_none().h(opts.h ?? 18).px(opts.px ?? 6).gap(4).items_center().rounded(opts.r ?? 5)
    .bg(color + "24").text_size(opts.size ?? 10.5).font_medium().text_color(color)
    .when(Boolean(opts.dot), (el) => el.child(div().size(6).rounded(3).bg(color).when(Boolean(opts.pulse), (d) => d.loop("opacity", { from: 0.35, to: 1, period: 1100 }))))
    .child(String(text ?? ""));
}

// ---------- paths ----------

export const isWin = (p) => /^[A-Za-z]:[\\/]/.test(p ?? "") || (p ?? "").includes("\\");
export const sepOf = (p) => (isWin(p) ? "\\" : "/");
export const join = (dir, ...parts) => [dir.replace(/[\\/]+$/, ""), ...parts].join(sepOf(dir));
export function parent(p) {
  const s = p.replace(/[\\/]+$/, "");
  const i = Math.max(s.lastIndexOf("\\"), s.lastIndexOf("/"));
  if (i <= 0) return null;
  const up = s.slice(0, i);
  return /^[A-Za-z]:$/.test(up) ? null : up; // stop above a drive root
}
export const baseName = (p) => (p ?? "").replace(/[\\/]+$/, "").split(/[\\/]/).pop() || p;
const same = (a, b) => (a ?? "").replace(/[\\/]+$/, "").replace(/\//g, "\\").toLowerCase() === (b ?? "").replace(/[\\/]+$/, "").replace(/\//g, "\\").toLowerCase();
export const samePath = same;

// Where a space is: the live folder of the tab it shows (then the other tabs in order), else its saved folder.
// Following the shown tab means a space that ever holds two projects shows the one you look at.
export function spaceDir(space) {
  if (!space) return null;
  const all = panes();
  const tabs = [...space.tabs].sort((a, b) => Number(Boolean(b.active)) - Number(Boolean(a.active)));
  for (const tab of tabs) {
    const p = all.find((x) => x.tab === tab.id && x.terminal && x.cwd);
    if (p) return p.cwd;
  }
  return space.folder || null;
}
export const activeSpace = () => spaces().find((s) => s.active) ?? null;

// Does this space belong to the project at root? Yes when at least one of its terminals works in root and none in
// another project (a parent folder such as home is neutral). Same rule as ai-relay.ps1 Get-ProjectSpace:
// a space's saved folder can belong to another project, so only live terminal folders count.
export function spaceHolds(space, root) {
  if (!space || !root) return false;
  const norm = (s) => String(s).replace(/\//g, "\\").replace(/\\+$/, "").toLowerCase();
  const r = norm(root);
  const tabIds = new Set(space.tabs.map((t) => t.id));
  let own = 0;
  for (const p of panes()) {
    if (!tabIds.has(p.tab) || !p.terminal || !p.cwd) continue;
    const c = norm(p.cwd);
    if (c === r || c.startsWith(r + "\\")) own++;
    else if (!r.startsWith(c + "\\")) return false;
  }
  return own > 0;
}

// The project root for a folder: the nearest folder upward with .ai/STATE.md
// (so a terminal cd'd into src/ still finds it), never the home folder itself.
export async function findRoot(dir, machine) {
  const h = home();
  let d = dir;
  for (let i = 0; d && i < 8; i++) {
    if (machine == null && same(d, h)) break;
    try { if ((await readTextFile(join(d, ".ai", "STATE.md"), { on: machine })) != null) return { root: d, setup: true }; } catch { /* unreachable */ }
    d = parent(d);
  }
  return { root: dir, setup: false };
}

// ---------- reading the protocol files ----------

const plain = (s) => s.replace(/\*\*|__|`/g, "").replace(/\[([^\]]+)\]\([^)]+\)/g, "$1").trim();

export function parseState(text) {
  const out = { updated: "", active: "", sections: {} };
  if (!text) return out;
  let cur = null;
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trimEnd();
    const h = /^##\s+(.+?)\s*(\(.*\))?\s*$/.exec(line);
    if (h) { cur = h[1].split("/")[0].trim().toLowerCase(); out.sections[cur] = []; continue; }
    if (!cur) {
      const u = /^Updated:\s*(.+)$/i.exec(line); if (u) out.updated = u[1].trim();
      const a = /^Active:\s*(.+)$/i.exec(line); if (a) out.active = a[1].trim();
      continue;
    }
    if (line.trim()) out.sections[cur].push(line);
  }
  return out;
}

// A section's list items: "1. foo", "- foo"; wrapped lines join their item.
export function items(lines = []) {
  const res = [];
  for (const l of lines) {
    const m = /^\s*(?:[-*+]|\d+[.)])\s+(.*)$/.exec(l);
    if (m && !/^\s{4,}/.test(l)) res.push(plain(m[1]));
    else if (res.length) res[res.length - 1] += " " + plain(l);
    else res.push(plain(l));
  }
  return res.filter(Boolean);
}

export const activeAgent = (active) => (active && !/^none\b/i.test(active) ? active : "");

// LOG lines: "YYYY-MM-DD HH:MM | signature | role | task | summary".
export function parseLog(text, n = 4) {
  if (!text) return [];
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    const p = line.split("|").map((s) => s.trim());
    if (p.length < 5 || !/^\d{4}-\d{2}-\d{2}/.test(p[0])) continue;
    const [d, tm] = p[0].split(/\s+/);
    const at = new Date(`${d}T${(tm ?? "00:00").padStart(5, "0")}:00`).getTime();
    rows.push({ at: isNaN(at) ? 0 : at, sig: p[1], tool: toolOf(p[1]), role: p[2], task: p[3], summary: p.slice(4).join(" | ") });
  }
  return rows.slice(-n).reverse();
}

// The relay's live status, or null. `live`: running or paused and its heartbeat is fresh.
export function parseRelay(text) {
  if (!text) return null;
  try {
    const s = JSON.parse(text.replace(/^\uFEFF/, ""));
    const updated = Date.parse(s.updated);
    const stale = !isNaN(updated) && Date.now() - updated > 60000;
    // "waiting": the relay is asking you something in its tab (no heartbeat while it waits).
    const state = (s.state === "running" || s.state === "paused") && stale ? "lost" : s.state;
    return { ...s, rawState: s.state, state, live: state === "running" || state === "paused" || state === "waiting" };
  } catch { return null; }
}

export const AGENT_NAME = (k) => AGENTS[k]?.name ?? (k ? k[0].toUpperCase() + k.slice(1) : "");

// The Quality level a stage ran at (status.json stages[], T-017 to T-019; D-059), or null: older relays write none.
// tip: who set the level, then the relay's note (headroom, a raised fix round, a second opinion), when there is one.
const QUALITY = { standard: ["Standard", "muted"], high: ["High", "ansi4"], max: ["Max", "ansi5"] };
const word = (v) => (typeof v === "string" ? v.trim() : "");
export function qualityChip(stage, t = theme()) {
  const level = word(stage?.quality).toLowerCase();
  if (!Object.prototype.hasOwnProperty.call(QUALITY, level)) return null;
  const [text, color] = QUALITY[level];
  const note = word(stage.qualityNote);
  const source = word(stage.qualitySource);
  const from = { task: "the task's Quality: line", run: "this run's setting", team: "the team's default", global: "the global default",
    switch: "relay quality, while running", escalation: "escalation after a failed round" }[source] ?? source;
  return { level, text, color: t[color] ?? t.muted, note, tip: [from ? `Quality ${text}: ${from}` : "", note].filter(Boolean).join("\n") };
}
// What the relay noted about a stage's memory (T-051; status.json stages[]): `cause: "memory"` = it ended without its
// marker for lack of memory ("failed: not enough memory", `causeText` says which signal), `memoryLow` = a done stage whose
// background command(s) Claude Code stopped for low memory, or Windows reported low memory during it (a warning, never a
// failure). null for every other stage; older relays write none.
export function stageNote(stage, t = theme()) {
  if (stage?.cause === "memory") {
    const why = word(stage.causeText);
    return { text: "failed: not enough memory", short: "no mem", warn: false, color: t.blocked ?? t.ansi1 ?? t.muted, tip: `Failed: ${why || "not enough memory"}` };
  }
  const low = word(stage?.memoryLow);
  if (!low) return null;
  const n = /stopped (\d+) background command/.exec(low)?.[1];
  return { text: n ? `low memory: ${n} background command(s) stopped` : "low memory", short: "low mem", warn: true, color: t.ansi3 ?? t.muted, tip: low };
}
// A stage that stopped on temporary API errors (T-064; status.json stages[].transient: { tries, last, gaveUp, total }):
// how often the relay told it to continue, and whether it gave up. null for every other stage; older relays write none.
export function transientNote(stage) {
  const r = stage?.transient;
  if (!r || typeof r !== "object") return null;
  const n = Number(r.total ?? r.tries) || 0;
  const gaveUp = r.gaveUp === true;
  if (!n && !gaveUp) return null;
  return `temporary error, retried ${n} time${n === 1 ? "" : "s"}${gaveUp ? " (gave up)" : ""}`;
}
// The Quality choice of a whole relay (T-023, T-032): the Start and the overnight dialogs offer the same levels.
export const QUALITY_LEVEL_CHOICES = [
  { value: "standard", label: "Standard", tip: "Cheaper models and lower effort; build stays at high." },
  { value: "high", label: "High", tip: "Today's picks." },
  { value: "max", label: "Max", tip: "Strongest models." },
];
export const MAX_NOTE = "Max: strongest models; may use extra credits (Fable). Risky tasks also get a second opinion when one is set up.";
// A running relay's Quality, for the overnight dialog: the run's level (status.json `quality`; "" when an older relay
// writes none) and whether `relay quality` set it, as far as the last stage that names a source can tell.
export function runQuality(r) {
  const level = word(r?.quality).toLowerCase();
  if (!Object.prototype.hasOwnProperty.call(QUALITY, level)) return { quality: "", qualitySwitched: false };
  const last = [].concat(r.stages ?? []).filter((s) => word(s?.qualitySource)).pop();
  return { quality: level, qualitySwitched: word(last?.qualitySource) === "switch" && word(last?.quality).toLowerCase() === level };
}
// The overnight dialog's relay calls in order, each the arguments for powershell: -MakeOvernight, and only when a level
// was picked, 'relay quality <level> -SwitchScope run' (D-059: an untouched choice passes nothing).
export function overnightCalls(relayPs1, { folder, until, maxCycles, quality }) {
  const call = (...args) => ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", relayPs1, ...args];
  const calls = [call("-MakeOvernight", "-Folder", folder, "-Until", until, "-MaxCycles", String(maxCycles))];
  if (Object.prototype.hasOwnProperty.call(QUALITY, quality)) calls.push(call("-SwitchQuality", quality, "-SwitchScope", "run", "-Folder", folder));
  return calls;
}
// The stages[] entry of the stage status.json is at, or null.
export const stageNow = (r) => (Array.isArray(r?.stages) ? r.stages.filter((s) => s?.n === r.stage).pop() : null) ?? null;

// Tasks that wait for you (T-027, D-062: a stage marked its task blocked). status.json: a top-level `needsYou` list of
// { task, why, role }, and `needsYou: true` + `why` on the queue entry. Older relays write neither: then nothing new.
export const needsYouList = (r) => [].concat(r?.needsYou ?? []).filter((x) => word(x?.task))
  .map((x) => ({ task: word(x.task), why: word(x.why), role: word(x.role) }));
export const entryNeedsYou = (q) => q?.needsYou === true;
export const needsYouTip = (list) => list.map((x) => `${x.task}: ${x.why}${x.role ? ` (set by ${x.role})` : ""}`).join("\n");

// Parallel lanes (T-049, D-077; the relay writes them since T-047). A run with lanes has a top-level `lanes` list in
// status.json: { lane, task, worktree, branch, state, stage: { state, stage, role, agent, label, round, verdict, pool } | null }.
// Lane 0 is a task held for room ("held"). A run without lanes has no such key: nothing here then, and no row changes.
export const LANE_LIVE = ["running", "merging"];
export function laneRows(r) {
  const n = (v) => (Number.isFinite(Number(v)) ? Number(v) : 0);
  return [].concat(Array.isArray(r?.lanes) ? r.lanes : []).filter((l) => l && typeof l === "object" && word(l.task))
    .map((l) => ({ lane: n(l.lane), task: word(l.task), state: word(l.state), branch: word(l.branch),
      stage: l.stage && typeof l.stage === "object" ? { state: word(l.stage.state), stage: n(l.stage.stage), role: word(l.stage.role), agent: word(l.stage.agent),
        label: word(l.stage.label), round: n(l.stage.round), verdict: word(l.stage.verdict), pool: word(l.stage.pool) } : null }))
    .sort((a, b) => (a.lane || 1e9) - (b.lane || 1e9));
}
export const lanesLive = (r) => laneRows(r).filter((l) => l.lane >= 1 && LANE_LIVE.includes(l.state)).length;
// "2 lanes running" while more than one lane works; nothing for one lane (or none).
export const laneNote = (r) => { const n = lanesLive(r); return n > 1 ? `${n} lanes running` : ""; };
// The lane a queued task is in now ("L1"), or "". Only lanes that work count, so a merged lane's task has no mark.
export const laneOfTask = (r, id) => { const l = laneRows(r).find((x) => x.task === id && x.lane >= 1 && LANE_LIVE.includes(x.state)); return l ? `L${l.lane}` : ""; };
// Stages grouped by their `lane` (a stage entry may carry one): [{ lane: 0 | k, stages }] in order of first appearance.
// A stage with no lane, or a run with no lanes at all, is lane 0: one group with every stage, as before lanes existed.
export function groupStagesByLane(stages) {
  const list = [].concat(Array.isArray(stages) ? stages : []).filter(Boolean);
  const groups = [];
  for (const s of list) {
    const k = Number.isInteger(s.lane) && s.lane >= 1 ? s.lane : 0;
    let g = groups.find((x) => x.lane === k);
    if (!g) { g = { lane: k, stages: [] }; groups.push(g); }
    g.stages.push(s);
  }
  return groups;
}
// The one-line text of a lane for its tooltip: "Lane 1 · T-043 · running · stage 4 executor · Codex · first pass · pool codex".
export function laneLine(l) {
  const s = l.stage;
  return [l.lane >= 1 ? `Lane ${l.lane}` : "Waiting for a lane", l.task, l.state,
    s && s.stage ? `stage ${s.stage}${s.role ? ` ${s.role}` : ""}` : "", s?.agent ? AGENT_NAME(s.agent) : "",
    s?.round > 0 ? `fix round ${s.round}` : word(s?.label), s?.pool ? `pool ${word(s.pool)}` : ""].filter(Boolean).join(" · ");
}

// "Stage 3 · tester · Codex · Max · 6 min · fix round 1/3" (the level only when the relay says it)
export function relayLine(r) {
  const parts = [`Stage ${r.stage}`];
  const waiting = needsYouList(r).length;
  if (waiting) parts.push(`needs you (${waiting})`);   // first: the drawer cuts a long line at the end
  if (r.role) parts.push(r.role);
  if (r.agent) parts.push(AGENT_NAME(r.agent));
  const quality = r.live ? qualityChip(stageNow(r)) : null;   // near the front: the drawer cuts a long line at the end
  if (quality) parts.push(quality.text);
  if (r.live && r.started) parts.push(minutes(Date.now() - Date.parse(r.started)));
  if (r.round > 0) parts.push(`fix round ${r.round}/${r.maxRounds}`);
  else if (r.label) parts.push(r.label);
  return parts.join(" · ");
}

// Everything the panel shows about one project, read fresh.
export async function readProject(root, machine) {
  const rd = async (...p) => { try { return await readTextFile(join(root, ".ai", ...p), { on: machine }); } catch { return null; } };
  const glob = async (p) => { try { return await readTextFile(p); } catch { return null; } };
  const [state, log, relay, plan, outlook, report, scout, tuning, pauseFile, stopFile, agyUsage] = await Promise.all([rd("STATE.md"), rd("LOG.md"), rd("relay", "status.json"),
    glob(planUsagePath()), glob(outlookPath()), glob(modelReportJsonPath()), glob(scoutPath()), glob(tuningPath()), rd("relay", "PAUSE"), rd("relay", "STOP"), glob(protoFile("usage", "antigravity.json"))]);
  if (state == null) return { root, setup: false };
  const st = parseState(state);
  return {
    root, setup: true, updated: st.updated, active: activeAgent(st.active),
    next: items(st.sections["next"]), status: items(st.sections["status"]),
    blockers: items(st.sections["blockers"]),
    log: parseLog(log, 4), relay: withControls(parseRelay(relay), pauseFile, stopFile), usage: withAgy(parseJson(plan), parseJson(agyUsage)), outlook: parseJson(outlook),
    scout: (() => { const s = parseJson(scout); if (!s) return null;
      const roles = {}; for (const [k, v] of Object.entries(s.roles ?? {})) roles[k] = { first: v.incumbent?.id ?? null, firstScore: v.incumbent?.quality ?? null,
        top: (v.leaderboard ?? []).slice(0, 3).map((x) => ({ id: x.id, q: x.quality, free: x.free, cost: x.costPerStage, measured: x.measured })), trial: v.trial ?? null };
      return { at: s.at, roles, proposals: (s.proposals ?? []).slice(0, 4), queued: (s.benchQueue ?? []).length,
               sources: (s.sources ?? []).map((x) => `${x.name}: ${x.status}`) }; })(),
    // The selection tuner (D-035): what it learned per task kind, and proposals waiting for you.
    tuning: (() => { const s = parseJson(tuning); if (!s) return null;
      return { at: s.at, labelled: s.stagesWithKind ?? 0, proposals: (s.proposals ?? []).slice(0, 4), worked: (s.whatWorked ?? []).slice(0, 3),
               applied: (s.applied ?? []).length }; })(),
    report: (() => { const r = parseJson(report); return r ? { at: r.at, stages: r.stages, cost: r.cost, days: r.days,
      suggestions: Array.isArray(r.suggestions) ? r.suggestions.filter((s) => !/^No relay stages recorded/.test(s)) : [],
      safe: Array.isArray(r.suggestions) ? r.suggestions.filter((s) => /^Remove .* from the OpenCode|: move it down\.$/.test(s)).length : 0 } : null; })(),
  };
}

// Plan usage (Claude, Codex) is saved by ai-relay.ps1 in planUsagePath(); Antigravity keeps none.
// The relay's defaults (roles, effort, models, rounds) are in relayDefaultsPath(), shared by the
// relay, the launcher and the agents.
// Model report actions: open it in the browser; make it fresh (optionally applying the safe suggestions).
export async function openModelReport() {
  await exec("rundll32", ["url.dll,FileProtocolHandler", modelReportPath().replace(/\//g, "\\")]).catch(() => null);
}
export async function runModelReport(apply) {
  const args = ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", modelReportPs1(), "-Quiet"];
  if (apply) args.push("-Apply");
  await exec("powershell", args).catch(() => null);
}
export function parseJson(text) { try { return text ? JSON.parse(text.replace(/^\uFEFF/, "")) : null; } catch { return null; } }

// ---------- the morning card (T-037, D-045): the day's roll-up of every project (tools/daily-rollup.ps1) ----------

export const MORNING_ROWS = 5;                             // "Needs you" rows shown; the rest is "and N more"
export const MORNING_DISMISSED = "ai-relay-kit.morning.dismissed";   // shared: the dates whose card you dismissed
export const dailyPath = (date, ext = "json") => protoFile("usage", "daily", `${date}.${ext}`);

// The local yyyy-MM-dd of the day `back` days before `now` (the tool names its files by the local date).
export function dayStamp(now, back = 0) {
  const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - back);
  const two = (n) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())}`;
}

// A report a click may open: an absolute path to a .md right under a project's .ai/reports, or "". The path comes from
// the project's runs.jsonl, and a hand-edited line must not make a click start something else.
export function reportFile(p) {
  const s = word(p);
  return /^([A-Za-z]:)?[\\/].*[\\/]\.ai[\\/]reports[\\/][^\\/:]+\.md$/i.test(s) && !/[\\/]\.\.[\\/]/.test(s) ? s : "";
}

// What the card says about one roll-up. Needs-you entries: text fields only, and one without a task and a why is
// dropped (T-036 R4); a project's task counts once, with its newest text (the list is newest first, R1). A task that
// is also listed as done keeps its row, goes last and says so: the roll-up doesn't say which came later, so a task
// that may wait for you is never hidden.
export function rollupSummary(j) {
  const count = (v) => (Number(v) > 0 ? Math.floor(Number(v)) : 0);
  const keyOf = (...parts) => JSON.stringify(parts).toLowerCase();
  const done = [].concat(j?.done ?? []).filter((d) => count(d?.count) > 0);
  const doneIds = new Set(done.flatMap((d) => [].concat(d.tasks ?? []).map((id) => keyOf(word(d.project), word(d.team), word(id)))));
  const seen = new Set(), needs = [];
  for (const x of [].concat(j?.needsYou ?? [])) {
    const n = { project: word(x?.project), team: word(x?.team), task: word(x?.task), why: word(x?.why), report: reportFile(x?.report) };
    if (!n.task && !n.why) continue;
    // The report's folder tells two projects with the same folder name apart.
    const key = keyOf(n.report.replace(/[\\/]\.ai[\\/]reports[\\/][^\\/]+$/i, "") || n.project, n.task || n.why);
    if (seen.has(key)) continue;
    seen.add(key);
    needs.push({ ...n, alsoDone: Boolean(n.task) && doneIds.has(keyOf(n.project, n.team, n.task)) });
  }
  return {
    needs: [...needs.filter((n) => !n.alsoDone), ...needs.filter((n) => n.alsoDone)],
    done: done.reduce((sum, d) => sum + count(d.count), 0),
    projects: new Set(done.map((d) => word(d.project).toLowerCase())).size,
    notApproved: count(j?.notApproved),
    // T-052 (D-099): tasks that did not get through (a STOP, a stage that failed) are told apart from the ones the judge
    // sent back. Older roll-ups have neither field: 0 and none.
    unfinished: count(j?.unfinished),
    unfinishedTasks: [].concat(j?.unfinishedTasks ?? []).map((x) => ({ project: word(x?.project), team: word(x?.team), task: word(x?.task), why: word(x?.why), report: reportFile(x?.report) }))
      .filter((x) => x.task || x.why),
  };
}

// One queue row's outcome (T-052, D-099). status.json `queueOutcomes` = { "<id>": { state: "unfinished" | "notApproved", text } }
// holds the relay's own words for tasks that ended without approval. Without it (an older relay) the row looks as before,
// except that a row still "running" in a relay that is no longer live was cut short: that is unfinished too.
export function queueOutcome(q, outcomes, live = true) {
  const o = outcomes && typeof outcomes === "object" && !Array.isArray(outcomes) ? outcomes[word(q?.id)] : null;
  if (o && typeof o === "object" && (o.state === "unfinished" || o.state === "notApproved")) return { state: o.state, text: word(o.text) };
  if (!live && q?.state === "running") return { state: "unfinished", text: "unfinished (the run ended during it)" };
  return { state: word(q?.state), text: "" };
}

// "Today" for a roll-up made this afternoon or evening; anything earlier covers the night: "Last night".
function morningTitle(generated, now) {
  const g = new Date(word(generated).replace(/(\.\d{3})\d+/, "$1"));   // PowerShell writes 7 digits of a second
  return !isNaN(g) && dayStamp(g) === dayStamp(now) && g.getHours() >= 12 ? "Today" : "Last night";
}

// The card, or null. files: [{ date, text }], today first, then yesterday (text null = no file for that day).
// The first day with something to say (needs you, or tasks done) is the card; a file that isn't a JSON object means no
// card; a dismissed day is no card, and an older day does not come back in its place.
export function morningCard(files, dismissed = [], now = new Date()) {
  for (const f of files ?? []) {
    if (f?.text == null) continue;
    const j = parseJson(f.text);
    if (!j || typeof j !== "object" || Array.isArray(j)) return null;
    const s = rollupSummary(j);
    if (!s.needs.length && !s.done && !s.unfinished) continue;   // T-052: a day whose only news is unfinished tasks is a card too
    return dismissed.includes(f.date) ? null : { date: f.date, title: morningTitle(j.generated, now), ...s };
  }
  return null;
}

// Today's and yesterday's roll-up as text: two small files on this computer, nothing from the projects.
export async function readMorning(now = new Date()) {
  return Promise.all([0, 1].map(async (back) => {
    const date = dayStamp(now, back);
    let text = null;
    try { text = await readTextFile(dailyPath(date)); } catch { /* not there */ }
    return { date, text: text ?? null };
  }));
}

export const morningDismissed = () => [].concat(shared(MORNING_DISMISSED) ?? []).filter((d) => typeof d === "string");
export const dismissMorning = (date) => setShared(MORNING_DISMISSED, [...morningDismissed().filter((d) => d !== date), date].slice(-14));

// Open a file in its default program (as the model report's button does).
export async function openFile(path) {
  await exec("rundll32", ["url.dll,FileProtocolHandler", path.replace(/\//g, "\\")]).catch(() => null);
}

// ---------- quieter notifications (T-012): one toast for each thing that needs you, a digest for the rest ----------
// usage/notify.jsonl lines: { id, at, project, title, body, level, terminal, kind?, key? }. kind "info" waits for the
// digest. "needs-you", a line without kind (older relays, the supervisor) and every level "error" toast at once.
export const PANEL_MOD = MOD.panel;
export const NOTICES_KEEP = 50;              // the recent list
export const DIGEST_MINUTES = 30;
const NOTICE_STALE = 15 * 60000;             // older than this when first seen: not toasted
const NOTICE_FINISHED = /: (queue|relay) finished$/;

export const notices = (text) => String(text ?? "").split(/\r?\n/).map(parseJson).filter((x) => x && x.id);

// relay-defaults.json "notifications": { digestMinutes (default 30), quiet (default false) }.
export function noticeSettings(text) {
  const n = parseJson(text)?.notifications;
  const m = n?.digestMinutes;
  return { digestMinutes: typeof m === "number" && m >= 0 ? m : DIGEST_MINUTES, quiet: n?.quiet === true };
}
export async function readNoticeSettings() {
  let text = null;
  try { text = await readTextFile(protoFile("relay-defaults.json")); } catch { /* the defaults */ }
  return noticeSettings(text);
}

const noticeTitle = (n) => String(n.title ?? "AI relay");
function noticeToast(n) {
  return { title: noticeTitle(n), body: String(n.body ?? ""), level: n.level ?? "info", timeout: n.level === "error" ? 0 : 12000,
           action: n.terminal ? { name: "pane.focus", args: { terminal: n.terminal } } : undefined };
}
// "3 updates" with the first three titles; after a finished relay or queue that line's own text leads.
function digestToast(pending, finished) {
  const rest = pending.filter((n) => n !== finished);
  const titles = (list) => list.slice(0, 3).map(noticeTitle).join("; ") + (list.length > 3 ? "; ..." : "");
  const common = { timeout: 12000, action: { name: `${PANEL_MOD}.notices` } };
  if (!finished) return { ...common, title: `${rest.length} update${rest.length === 1 ? "" : "s"}`, body: titles(rest), level: "info" };
  const more = rest.length ? `${rest.length} more update${rest.length === 1 ? "" : "s"}: ${titles(rest)}` : "";
  return { ...common, title: noticeTitle(finished), body: [String(finished.body ?? ""), more].filter(Boolean).join(" | "), level: finished.level ?? "info" };
}

// One poll, without side effects: the file's lines in, the toasts to show and the next state out.
// state: null at the start (what is already there is not toasted), else { seen, pending, since, unread, recent }.
export function noticeStep(state, items, now, cfg = noticeSettings(null)) {
  const recent = items.slice(-NOTICES_KEEP);
  if (!state) return { state: { seen: new Set(items.map((x) => x.id)), pending: [], since: 0, unread: 0, recent }, toasts: [] };
  const seen = new Set(state.seen);
  let pending = cfg.quiet ? [] : [...state.pending];
  let since = state.since, unread = state.unread, finished = null;
  const toasts = [];
  for (const n of items) {
    if (seen.has(n.id)) continue;
    seen.add(n.id);
    unread++;
    if (now - Date.parse(n.at) > NOTICE_STALE) continue;   // old news: in the list only
    if (n.kind !== "info" || n.level === "error") { toasts.push(noticeToast(n)); continue; }
    if (cfg.quiet) continue;
    if (!pending.length) since = now;
    pending.push(n);
    if (NOTICE_FINISHED.test(noticeTitle(n))) finished = n;
  }
  if (pending.length && (finished || now - since >= cfg.digestMinutes * 60000)) {
    toasts.push(digestToast(pending, finished));
    pending = [];
  }
  return { state: { seen, pending, since, unread, recent }, toasts };
}

// The recent list: this mod as a dialog (the digest toast and the panel's header button open it).
export const noticesOverlay = () => ({ mod: PANEL_MOD, kind: "dialog", width: 560, height: 520, props: { notices: true } });
// "21:51", or "Dec 3 21:51" for another day. PowerShell writes 7 digits of a second.
export function noticeTime(at, now = new Date()) {
  const d = new Date(String(at ?? "").replace(/(\.\d{3})\d+/, "$1"));
  if (isNaN(d)) return "";
  const time = `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
  if (d.toDateString() === now.toDateString()) return time;
  return `${["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][d.getMonth()]} ${d.getDate()} ${time}`;
}

// ---------- the setup wizard (T-011): the relay guide's steps (docs/guide.md) as a form ----------
// The guide is 'ai-relay.ps1 -Guide -Json': a JSON array of steps { id, title, state, detail, action }. It starts
// PowerShell, so it runs when the panel starts and on demand only. Everything here builds data or an argument list;
// the panel and the wizard overlay render it and run it.
export const GUIDE_MOD = MOD.guide;
export const LAUNCHER_MOD = MOD.launcher;
export const GUIDE_RESULT = "ai-relay-kit.guide.result";      // shared: the wizard's last check, for the panel's card
export const GUIDE_DISMISSED = "ai-relay-kit.guide.dismissed";// shared: you dismissed the card
const GUIDE_NEEDS = ["agents", "plans", "sample"];    // one of these to do shows the card
export const GUIDE_STATE = {
  ok: { label: "OK", icon: "check", color: "ansi2" }, todo: { label: "To do", icon: "activity", color: "ansi3" },
  info: { label: "Good to know", icon: "list", color: "muted" }, skip: { label: "Skipped", icon: "pause", color: "dim" },
};
const psFile = (script, ...args) => ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, ...args];

// A folder as one argument: forward slashes and no closing one (a closing \ would swallow the quote after it).
export function folderArg(p) {
  const s = isWin(p) ? String(p).replace(/\\/g, "/") : String(p ?? "");
  const cut = s.replace(/\/+$/, "");
  return !cut || /^[A-Za-z]:$/.test(cut) ? `${cut}/` : cut;
}
const inFolder = (folder) => (folder ? ["-Folder", folderArg(folder)] : []);
export const guideArgs = (relayPs1, folder) => psFile(relayPs1, "-Guide", "-Json", ...inFolder(folder));

// The last line of an output that starts with `open` ("[" or "{"), parsed; null when there is none.
const lastJson = (text, open) => parseJson(String(text ?? "").replace(/^﻿/, "").split(/\r?\n/).filter((l) => l.trim().startsWith(open)).pop()?.trim());

function guideAction(a) {
  if (!a || typeof a !== "object" || !word(a.kind) || !word(a.label)) return null;
  const out = { kind: word(a.kind), label: word(a.label), command: word(a.command) };
  for (const k of ["path", "url", "key", "folder", "goal", "team", "quality"]) if (word(a[k])) out[k] = word(a[k]);
  for (const k of ["args", "choices"]) if (a[k] != null) out[k] = [].concat(a[k]).map(word).filter(Boolean);
  return out;
}

// The steps, or null when the text is not what the guide prints.
export function parseGuide(text) {
  const list = lastJson(text, "[");
  if (!Array.isArray(list) || !list.length) return null;
  if (!list.every((s) => word(s?.id) && word(s?.title) && Object.prototype.hasOwnProperty.call(GUIDE_STATE, s?.state))) return null;
  return list.map((s) => ({ id: word(s.id), title: word(s.title), state: s.state, detail: String(s.detail ?? ""), action: guideAction(s.action) }));
}

// What exec said when it didn't work, short enough for a card or a tooltip.
const execWhy = (r) => (word(r?.stderr) || word(r?.stdout) || `exit code ${r?.code}`).slice(0, 300);

// One check: { at, ok, why, steps }. A guide that is missing, fails or prints something else is ok = false.
export async function runGuide(relayPs1, folder) {
  let why = "";
  try {
    const r = await exec("powershell", guideArgs(relayPs1, folder), { timeout: 60000 });
    const steps = r.code === 0 ? parseGuide(r.stdout) : null;
    if (steps) return { at: Date.now(), ok: true, why: "", steps };
    why = r.code === 0 ? "the guide printed no steps" : execWhy(r);
  } catch (e) { why = String(e?.message ?? e).slice(0, 300); }
  return { at: Date.now(), ok: false, why, steps: [] };
}

// What the wizard shares with the panel: the states only, not the texts.
export const guideSummary = (r) => ({ at: r.at, ok: r.ok, why: r.why, steps: r.steps.map(({ id, title, state }) => ({ id, title, state })) });
// The panel's own check, or the wizard's when it is newer. Nothing before the panel's own: a stored one may be days old.
export const latestGuide = (own, other) => (!own ? null : Number(other?.at) > own.at && Array.isArray(other.steps) ? other : own);

// The panel's card, or null. Shown while agents, plans or the sample run is to do, or when the check failed.
export function guideCard(result, dismissed) {
  if (!result || dismissed === true) return null;
  if (!result.ok) return { failed: true, title: "Set up AI Relay: couldn't check", why: word(result.why) };
  if (!result.steps.some((s) => GUIDE_NEEDS.includes(s.id) && s.state === "todo")) return null;
  const todo = result.steps.filter((s) => s.state === "todo");
  const done = result.steps.length - todo.length;   // nothing left to do there: ok, good to know or skipped
  return { failed: false, title: `Set up AI Relay (${done} of ${result.steps.length} done)`, todo: todo.map((s) => s.title) };
}

// The step the wizard opens on: the first to do, else the first.
export const firstStep = (steps) => (steps.find((s) => s.state === "todo") ?? steps[0])?.id ?? "";

// ---------- the wizard's actions ----------
export const guideOverlay = (folder) => ({ mod: GUIDE_MOD, kind: "dialog", width: 640, height: 640, props: { folder: folder ?? null } });

// open / link: what the system opens, as exec arguments for rundll32; null for anything but a document or an https page.
export function openArgs(action) {
  const target = action?.kind === "link" && /^https:\/\/[^\s"]+$/.test(action.url ?? "") ? action.url
    : action?.kind === "open" && /^([A-Za-z]:)?[\\/].*\.(md|txt)$/i.test(action.path ?? "") ? action.path.replace(/\//g, "\\") : null;
  return target ? ["url.dll,FileProtocolHandler", target] : null;
}

// check: the read-only relay commands the guide names, as powershell arguments; null for any other words.
export function checkArgs(relayPs1, folder, words) {
  const [verb, sub, name, ...rest] = [].concat(words ?? []);
  const plain = (s) => /^[A-Za-z0-9][\w.-]*$/.test(s ?? "");
  if (rest.length || (name !== undefined && !plain(name))) return null;
  if (verb === "config" && sub === "validate") return psFile(relayPs1, "-ConfigCmd", "validate", ...(name ? ["-ConfigArg", name] : []), ...inFolder(folder));
  if (verb === "team" && sub === "show" && name) return psFile(relayPs1, "-TeamCmd", "show", "-TeamArg", name, ...inFolder(folder));
  return null;
}

// config: 'relay config set' with -Json, which never asks: without -Yes it is the dry run (exit 2, the diff), and -Yes
// writes (only after the user clicked Apply on that diff). null when the key or the value can't be passed as typed.
export function configArgs(relayPs1, { folder, key, value, apply }) {
  const v = String(value ?? "").trim();
  if (!/^[A-Za-z][\w.\[\]-]*$/.test(key ?? "") || !v || v.startsWith("-") || v.endsWith("\\") || /["\r\n]/.test(v)) return null;
  return psFile(relayPs1, "-ConfigCmd", "set", "-ConfigArg", key, "-ConfigValue", v, ...inFolder(folder), "-Json", ...(apply === true ? ["-Yes"] : []));
}

// What 'relay config set -Json' answered. canApply: a dry run with a diff and no errors.
export function configReply(r) {
  const j = lastJson(r?.stdout, "{");
  const list = (v) => [].concat(v ?? []).map((x) => String(x));
  if (!j || typeof j !== "object" || Array.isArray(j)) {
    return { ok: false, canApply: false, changed: false, applied: false, diff: [], errors: [execWhy(r)], notes: [] };
  }
  const errors = list(j.errors), diff = list(j.diff);
  const applied = j.applied === true && r.code === 0;
  const changed = j.changed === true;
  return { ok: !errors.length && (r.code === 0 || r.code === 2), canApply: !errors.length && changed && !applied && r.code === 2 && diff.length > 0,
    changed, applied, diff, errors, notes: [...list(j.warnings), ...list(j.notes)] };
}

// How to take a written setting back, as 'relay config' prints it.
export const undoHint = (key) => `relay config undo${String(key).startsWith("plans.") ? " plans" : ""}`;

// A single-quoted PowerShell string (the curly quotes end one too).
const psQuote = (s) => `'${String(s).replace(/['‘’‚‛]/g, "$&$&")}'`;

// sample: make the throwaway project (relay-guide.ps1's own New-GuideSample: never over a folder with other things in
// it). It starts nothing: the Start dialog does that, when you press Start there.
export function sampleArgs(relayPs1, folder) {
  const script = String(relayPs1).replace(/[^\\/]+$/, "relay-guide.ps1");
  return ["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command",
    `try { . ${psQuote(script)}; $null = New-GuideSample $null ${psQuote(folder)} } catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }`];
}

// What the Start dialog is filled with for the sample run (the guide's command: coding team, standard, one fix round).
export const samplePreset = (action) => (action?.kind === "sample" && action.folder && action.goal
  ? { folder: action.folder, goal: action.goal, team: action.team ?? "coding", quality: action.quality ?? "standard", rounds: 1 } : null);
export const launcherOverlay = (preset) => ({ mod: LAUNCHER_MOD, kind: "dialog", width: 600, height: 820, props: { preset } });

// ---------- actions ----------

const spaceOf = (id) => spaces().find((s) => s.id === id) ?? activeSpace();

export function startAgent(key, { space, folder, name, message }) {
  const a = AGENTS[key];
  if (!a) return;
  const args = { name: name ?? `${a.name} · continue`, space, folder: folder ?? undefined };
  // Antigravity rejects Herdr's task argument: its first message goes in argv after -i.
  if (key === "antigravity") run("tab.new", { ...args, argv: [...a.run, "-i", message] });
  // OpenCode takes its first message as --prompt.
  else if (key === "opencode") run("tab.new", { ...args, argv: [...a.run, "--prompt", message] });
  else run("tab.new", { ...args, argv: a.run, task: message });
}
export const continueWith = (key, space, folder) => startAgent(key, { space, folder, message: "continue" });
export const setupProtocol = (space, folder) => startAgent("claude", { space, folder, name: "Claude · set up", message: "set up the protocol" });

// A review from a different agent than the one in the focused pane; else Claude asks one.
export async function getReview(space, folder) {
  const f = focused();
  const a = f?.terminal ? agents().find((x) => x.address === f.terminal) : null;
  const mine = a ? agentKeyOf(a.program?.key ?? a.app) : null;
  if (a && mine) {
    const other = mine === "claude" ? "codex" : "claude";
    await exec("hc", ["send", a.address, `get a review from ${other} and report back`]).catch(() => null);
    return;
  }
  startAgent("claude", { space, folder, name: "Claude · review", message: "get a review from codex and report back" });
}

// Relay controls: mods only write under the app folder, so the control files go through cmd.
// Pause and Stop act between stages, so a click shows at once as "pausing / stopping after this stage" (the control
// file exists while the relay is still running): pausing, stopping. pauseText/stopText = what a control file read gave
// (null = no file). The relay also reports pauseRequested/stopRequested in its heartbeat.
// Antigravity's quota per model group (usage/antigravity.json, from agy /usage): used when plan.json lacks it
// (relays started before 2026-11-27 rewrite plan.json without it).
export function withAgy(u, a) {
  if (!a?.groups || (u && u.antigravity)) return u;
  return { ...(u ?? {}), antigravity: { at: a.at, gemini: a.groups.gemini, other: a.groups.other } };
}
export function withControls(r, pauseText, stopText) {
  if (!r) return r;
  // Relays from before 2026-11-27 write no heartbeat while paused: still paused while their PAUSE file exists.
  if (r.state === "lost" && r.rawState === "paused" && pauseText != null) r = { ...r, state: "paused", live: true };
  const busy = r.state === "running" || r.state === "waiting";
  return { ...r, pausing: busy && (pauseText != null || Boolean(r.pauseRequested)),
           stopping: (busy || r.state === "paused") && (stopText != null || Boolean(r.stopRequested)) };
}
export async function relayControl(root, what, machine) {
  const dir = join(root, ".ai", "relay");
  const win = isWin(root);
  const touch = (f) => (win ? exec("cmd", ["/c", "type", "nul", ">", join(dir, f)], { on: machine }) : exec("sh", ["-c", `touch "${join(dir, f)}"`], { on: machine }));
  const rm = (f) => (win ? exec("cmd", ["/c", "del", "/q", join(dir, f)], { on: machine }) : exec("sh", ["-c", `rm -f "${join(dir, f)}"`], { on: machine }));
  try {
    if (what === "pause") await touch("PAUSE");
    else if (what === "resume") await rm("PAUSE");
    else if (what === "stop") await touch("STOP");
    else if (what === "unstop") await rm("STOP");             // take a Stop back before the stage ends
    else if (what === "overnight") await touch("OVERNIGHT");   // switch the running relay to overnight mode
  } catch { /* the relay folder is gone */ }
}

// The handoff viewer, split to the right of the focused pane (or as its own tab).
export function openHandoff(root, file = "HANDOFF", space) {
  const f = focused();
  const props = { folder: root, file };
  const tab = spaceOf(space)?.tabs.find((x) => x.active);
  const pane = f?.pane ?? panes().find((p) => p.tab === tab?.id && p.focused)?.pane ?? panes().find((p) => p.tab === tab?.id)?.pane;
  if (pane) run("pane.split", { direction: "right", pane, mod: MOD.handoff, props });
  else run("tab.new", { space, name: "Handoff", mod: MOD.handoff, props });
}

export const openLauncher = () => run("mod.open", { name: MOD.launcher });
export const openCommands = () => run("mod.open", { name: MOD.commands });

// Remembered launcher choices per project.
export const CHOICES = "ai-relay-kit.choices";
export const choiceFor = (root) => (shared(CHOICES) ?? {})[(root ?? "").toLowerCase()] ?? null;
export const rememberChoice = (root, c) => setShared(CHOICES, { ...(shared(CHOICES) ?? {}), [(root ?? "").toLowerCase()]: c });

// Find layout nodes (the sidebar decides the compact rail).
export function findNode(node, id) {
  if (node?.id === id) return node;
  for (const child of node?.children ?? []) { const f = findNode(child, id); if (f) return f; }
  return null;
}
// The block that shows a given mod, wherever the layout put it.
export function findModNode(node, mod) {
  if (node?.content?.mod === mod) return node;
  for (const child of node?.children ?? []) { const f = findModNode(child, mod); if (f) return f; }
  return null;
}

// Show the panel (unhide its block, and the sidebar if the panel sits in it) and give it the keyboard.
export function focusPanel() {
  const root = layout();
  const node = findModNode(root, MOD.panel);
  const sidebar = findNode(root, "sidebar");
  if (node && sidebar && findModNode(sidebar, MOD.panel)) {
    if (sidebar.hidden) run("layout.show", { id: "sidebar" });
    if ((sidebar.size?.px ?? 999) < 160) run("layout.resize", { id: "sidebar", px: shared("sidebar.width") ?? 268 });
  }
  if (node?.hidden && node.id) run("layout.show", { id: node.id });
  setShared(SHARED_FOCUS, Date.now());
}

// ---------- setup (Windows only for now: payload/setup.ps1) ----------

export const onWindows = () => (win()?.platform ? win().platform === "windows" : isWin(home()));

// Runs one setup.ps1 action; resolves with its JSON result ({ ok, error?, ... }).
export async function setupAction(action, extra = []) {
  const args = ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", setupPs1(), "-Action", action, ...extra, "-HerdrHome", appHome()];
  try {
    const r = await exec("powershell", args, { timeout: 120000 });
    const line = (r.stdout ?? "").trim().split(/\r?\n/).filter((l) => l.trim().startsWith("{")).pop();
    const j = line ? JSON.parse(line) : null;
    return j ?? { ok: false, error: (r.stderr || r.stdout || "no output").trim().slice(0, 300) };
  } catch (e) {
    return { ok: false, error: String(e?.message ?? e) };
  }
}

// Opens an official install page in the default browser (nothing is downloaded or run).
export function openUrl(url) {
  if (!/^https:\/\//.test(url)) return;
  exec("rundll32", ["url.dll,FileProtocolHandler", url]).catch(() => null);
}
