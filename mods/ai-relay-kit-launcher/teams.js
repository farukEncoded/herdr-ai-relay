// Which teams the Start AI relay dialog offers (T-005), and its Quality and Advanced rules (T-023). No Herdr import,
// so tests/launcher-teams.tests.mjs can load it. The relay itself is the authority: `ai-relay.ps1 -TeamCmd list -Json`
// finds team packs too.

// Quality (D-043, D-059): one level for the whole relay. -Quality beats a team's own quality map, so "default"
// passes nothing and the relay decides as before.
export const QUALITY_LEVELS = ["standard", "high", "max"];
export function qualityArgs(choice) { return QUALITY_LEVELS.includes(choice) ? ["-Quality", choice] : []; }

// The Default choice's label: relay-defaults.json quality.default, else the built-in High.
export function defaultQualityLabel(relayDefaults) {
  const d = String(relayDefaults?.quality?.default ?? "").trim().toLowerCase();
  const level = QUALITY_LEVELS.includes(d) ? d : "high";
  return `Default (${level.charAt(0).toUpperCase()}${level.slice(1)})`;
}

// Is Advanced (effort and model per role) open? As you left it in this project; else open when either is not the
// default, so nothing you set is hidden.
export function advancedOpen(effortMode, modelMode, remembered) {
  if (typeof remembered === "boolean") return remembered;
  return effortMode !== "recommended" || modelMode !== "default";
}

// The built-in coding team (same as ai-relay.ps1's): there even when nothing else can be read.
export const CODING = [
  { role: "planner", agent: "claude", effort: "high", once: true, kind: "plan" },
  { role: "executor", agent: "antigravity", effort: "high", kind: "build" },
  { role: "tester", agent: "codex", effort: "medium", kind: "check" },
  { role: "reviewer", agent: "claude", effort: "high", judge: true, kind: "judge" },
];

// The JSON array in the command's output, or null when there is none.
export function parseTeamList(stdout) {
  const s = String(stdout ?? "");
  const a = s.indexOf("["), b = s.lastIndexOf("]");
  if (a < 0 || b < a) return null;
  try { const list = JSON.parse(s.slice(a, b + 1)); return Array.isArray(list) ? list : null; } catch { return null; }
}

// name -> roles. defTeams: relay-defaults.json "teams"; packList: the parsed team list (broken packs are left out);
// normTeam: the dialog's role rules. coding is always first.
// A defaults entry is the role list or { roles?, quality? } (D-056; the relay reads quality itself). It wins over a
// pack of the same name, except an object without a roles list: that one leaves the pack's roles in place.
export function mergeTeams(defTeams, packList, normTeam) {
  const teams = { coding: normTeam(CODING) };
  const add = (name, list) => {
    const key = String(name ?? "").toLowerCase();
    const roles = normTeam(list);
    if (key && !key.startsWith("_") && roles.length) teams[key] = roles;
  };
  const own = new Set();
  for (const [name, entry] of Object.entries(defTeams ?? {})) {
    const object = Boolean(entry) && typeof entry === "object" && !Array.isArray(entry);
    if (object && !Array.isArray(entry.roles)) continue;
    own.add(name.toLowerCase());
    add(name, object ? entry.roles : entry);
  }
  for (const p of Array.isArray(packList) ? packList : []) {
    if (!p?.name || p.error || own.has(String(p.name).toLowerCase())) continue;
    add(p.name, p.roles);
  }
  return teams;
}
