// Shared helpers for the AI Relay Kit mods (ai-relay-kit = the panel, -launcher, -commands,
// -handoff, -drawer, -overnight, -terminals). Mods can't import across folders, so this file is copied into each of
// them. EDIT ONLY mods/ai-relay-kit/lib.js, then run tools/sync-lib.ps1 (in the kit's repo).
// Nothing here is tied to one machine: paths come from home() / appHome() at run time.

import { svg, image, div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { spaces, panes, agents, focused, keys, layout, readTextFile, exec, run, home, appHome, theme, shared, setShared, settings, window as win } from "herdr";

// The kit's mods. Renamed on a clash? Change the names here, then run tools/sync-lib.ps1.
export const MOD = {
  panel: "ai-relay-kit", launcher: "ai-relay-kit-launcher", commands: "ai-relay-kit-commands",
  handoff: "ai-relay-kit-handoff", drawer: "ai-relay-kit-drawer", overnight: "ai-relay-kit-overnight",
  terminals: "ai-relay-kit-terminals",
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

// "Stage 3 · tester · Codex · 6 min · fix round 1/3"
export function relayLine(r) {
  const parts = [`Stage ${r.stage}`];
  if (r.role) parts.push(r.role);
  if (r.agent) parts.push(AGENT_NAME(r.agent));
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
