// Terminals (T-003, D-047): every live terminal with its ID (the hc address, e.g. t1k6), the relay project, role and
// stage that owns it, its tab, agent and folder. Herdr's own picker (Ctrl+Shift+K) shows no IDs, and Herdr restores
// it when it is edited, so this is a mod of its own: Ctrl+Alt+T (mod.open, any layout) or "AI: Terminals and their
// IDs" in AI commands. Type to filter, Up/Down, Enter goes to it (a terminal without a tab opens as a peek), the
// copy button copies its ID.

import { View, div } from "gpui-kit";
import { v_flex, h_flex, InputState, Input, ScrollHandle } from "gpui-base";
import { theme, run, closeOverlay, props, readTextFile, checking, terminals, panes, spaces, settings } from "herdr";
import { icon, join, parseRelay, baseName, machineOf, qualifyId } from "./lib.js";

const ROW_H = 30;
const GROUP_H = 27;   // a group header ("machine · space"), fixed so the list height below is exact

export default class AiTerminals extends View {
  init(_props, cx) {
    this.query = "";
    this.at = 0;
    this.copied = "";
    this.owners = new Map();
    this.scroll = ScrollHandle.new();
    this.input = InputState.new({ placeholder: "Find a terminal: ID, agent, folder, space or relay role…" });
    this.input.on("change", (_e, cx) => { this.query = this.input.value(); this.at = 0; this.scroll.scroll_to_item(0); cx.notify(); });
    this.input.on("submit", () => this.go(this.rows()[this.at]));
    this.input.focus();
    cx.timer.after(400, () => this.input.focus());
    if (checking()) return;
    cx.spawn(async (cx) => this.loadOwners(cx));
    cx.timer.every(5000, (cx) => cx.spawn(async (cx) => this.loadOwners(cx)));
  }

  // Which relay owns a terminal: each distinct folder's .ai/relay/status.json (the relay's own tab, finished stages,
  // and the running stage, which is in the top-level fields until it ends). A live relay's claim beats an ended one's.
  async loadOwners(cx) {
    const owners = new Map();
    const seen = new Set();
    const ps = panes();
    const claim = (id, o) => { const had = owners.get(id); if (!had || o.live || !had.live) owners.set(id, o); };
    for (const x of terminals().filter((t) => t.state === "live")) {
      const cwd = ps.find((q) => q.terminal === x.address)?.cwd ?? x.cwd;
      const machine = machineOf(x.address);
      if (!cwd || seen.has(`${machine}|${cwd}`)) continue;
      seen.add(`${machine}|${cwd}`);
      let r = null;
      try { r = parseRelay(await readTextFile(join(cwd, ".ai", "relay", "status.json"), { on: machine })); } catch { /* no relay here */ }
      if (!r) continue;
      const project = baseName(cwd);
      if (r.relayTerminal) claim(qualifyId(machine, r.relayTerminal), { project, role: "relay", n: 0, live: r.live });
      for (const s of r.stages ?? []) if (s.terminal) claim(qualifyId(machine, s.terminal), { project, role: s.role, n: s.n, live: r.live });
      if (r.terminal && r.role) claim(qualifyId(machine, r.terminal), { project, role: r.role, n: r.stage, live: r.live });
    }
    this.owners = owners;
    cx.notify();
  }

  rows() {
    const words = this.query.toLowerCase().split(/\s+/).filter(Boolean);
    const ps = panes();
    const tabInfo = new Map();
    for (const w of spaces()) for (const tb of w.tabs ?? []) tabInfo.set(tb.id, { space: w.name, si: w.index, tab: tb.name, ti: tb.index });
    const spaceIndex = new Map(spaces().map((w) => [w.name, w.index]));
    const rows = terminals().filter((x) => x.state === "live").map((x) => {
      const p = ps.find((q) => q.terminal === x.address);
      const where = String(x.where ?? "").split(" / ");
      const ti = p ? tabInfo.get(p.tab) : null;
      return {
        id: String(x.address), machine: machineOf(x.address), status: String(x.status ?? p?.status ?? ""), hasPane: Boolean(p),
        agent: x.program?.name ?? x.agent ?? "", cwd: p?.cwd ?? x.cwd ?? "",
        space: ti?.space ?? where[0] ?? "", tab: ti?.tab ?? where.slice(1).join(" / "), owner: this.owners.get(String(x.address)) ?? null,
        // Herdr's own order (spaces, then tabs); a terminal without a tab in this window goes last in its space.
        si: ti?.si ?? spaceIndex.get(where[0]) ?? 9999, ti: ti?.ti ?? 9999,
      };
    });
    const text = (r) => [r.id, r.agent, r.cwd, r.space, r.tab, r.machine ?? "", r.status,
      r.owner ? `${r.owner.project} ${r.owner.role} stage ${r.owner.n}` : ""].join(" ").toLowerCase();
    return rows.filter((r) => words.every((w) => text(r).includes(w)))
      .sort((a, b) => (a.machine ?? "").localeCompare(b.machine ?? "") || a.si - b.si || a.space.localeCompare(b.space)
        || a.ti - b.ti || a.tab.localeCompare(b.tab, undefined, { numeric: true }) || a.id.localeCompare(b.id));
  }

  // Enter / click: go to it. A terminal with no tab in this window (hc run --bg helpers) opens as a peek.
  go(r) {
    if (!r) return;
    closeOverlay(props().overlay);
    run(r.hasPane ? "pane.focus" : "terminal.peek", { terminal: r.id });
  }

  copy(cx, id) {
    cx.write_to_clipboard(id);
    this.copied = id;
    cx.notify();
    cx.timer.after(1500, (cx) => { if (this.copied === id) { this.copied = ""; cx.notify(); } });
  }

  render() {
    const t = theme();
    const rows = this.rows();
    const n = rows.length;
    if (this.at >= n) this.at = Math.max(0, n - 1);
    const glyph = (st) => div().w(10).flex_none().text_size(10).text_color(st === "working" ? t.accent : st === "blocked" ? t.blocked : st === "done" ? t.ansi2 : t.dim)
      .child(st === "idle" || st === "done" ? "○" : st ? "●" : "·");
    const list = [];
    const childOf = [];   // row index -> its index among the list's children (group headers count), for scroll_to_item
    let group = null;
    rows.forEach((r, i) => {
      const g = `${r.machine ? `${r.machine} · ` : ""}${r.space || "(no space)"}`;
      if (g !== group) {
        group = g;
        list.push(div().h(GROUP_H).px(10).pt(8).pb(2).flex_none().text_size(10.5).font_semibold().text_color(t.dim).child(g));
      }
      childOf[i] = list.length;
      const o = r.owner;
      const stage = o ? `${o.role}${o.n ? ` (stage ${o.n})` : ""}${o.live ? "" : " · ended"}` : "";
      list.push(h_flex().id(`term-${r.id}`).h(ROW_H).px(10).gap(8).items_center().rounded(7).flex_none()
        .bg(i === this.at ? t.selected : t.popover).cursor_pointer().hover((s) => s.bg(t.hover))
        .tooltip([`ID ${r.id}${r.machine ? ` (on ${r.machine})` : ""}`, r.agent, r.cwd, `${r.space} / ${r.tab}${r.hasPane ? "" : " (no tab here: opens as a peek)"}`,
          o ? `${o.project} · ${stage}` : "", r.status ? `status: ${r.status}` : ""].filter(Boolean).join("\n"))
        .on_click(() => this.go(r))
        .child(glyph(r.status))
        .child(div().w(r.machine ? 120 : 52).flex_none().truncate().font_family(settings()?.font_family ?? "JetBrains Mono").text_size(12).text_color(t.foreground).child(r.id))
        .child(div().flex_1().min_w(0).truncate().text_size(12).text_color(t.muted).child([r.tab, r.agent].filter(Boolean).join(" · ")))
        // The project may shorten; the role and stage number never do (R2).
        .when(Boolean(o), (el) => el.child(h_flex().flex_none().max_w(260).gap(4).items_center().text_size(11).text_color(o.live ? t.accent : t.dim)
          .child(div().min_w(0).truncate().child(o.project))
          .child(div().flex_none().child(`· ${stage}`))))
        .child(h_flex().id(`copy-${r.id}`).h(20).px(6).items_center().rounded(5).flex_none().border(1).border_color(t.border)
          .text_size(10.5).text_color(this.copied === r.id ? t.ansi2 : t.dim).hover((s) => s.bg(t.hover).text_color(t.foreground))
          .tooltip(`Copy ${r.id}`)
          .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
          .on_click((_e, cx) => { cx.stop_propagation(); this.copy(cx, r.id); })
          .child(this.copied === r.id ? "copied" : "copy")));
    });
    const move = (to, cx) => {
      this.at = Math.max(0, Math.min(n - 1, to));
      if (n) this.scroll.scroll_to_item(this.at === 0 ? 0 : childOf[this.at]);   // first row: show its group header too
      cx.stop_propagation();
      cx.notify();
    };
    // A popup is as tall as its content, so the list gets a height of its own: up to about 15 rows, then it scrolls.
    const groups = list.length - n;
    const listH = Math.min(15 * ROW_H, Math.max(ROW_H, n * ROW_H + groups * GROUP_H)) + 10;
    return v_flex().id("ai-terminals").w_full().h(46 + listH + 26).bg(t.popover).text_size(12.8)
      .on_key_down((e, cx) => {
        if (e.key === "down") move(this.at + 1, cx);
        else if (e.key === "up") move(this.at - 1, cx);
        else if (e.key === "pagedown") move(this.at + 10, cx);
        else if (e.key === "pageup") move(this.at - 10, cx);
      })
      .child(h_flex().h(46).px(14).gap(10).items_center().flex_none().border_b(1).border_color(t.border)
        .child(h_flex().text_color(t.muted).child(icon("command", 15)))
        .child(Input.new(this.input).flex_1().h(30).px(0).border_0().bg(t.popover).text_size(13.5).text_color(t.foreground))
        .child(div().text_size(11).text_color(t.dim).flex_none().child(`${n} terminal${n === 1 ? "" : "s"}`)))
      .child(v_flex().id("ai-terminals-rows").flex_1().min_h(0).p(5).overflow_y_scrollbar().track_scroll(this.scroll)
        .when(n === 0, (el) => el.child(div().p(10).text_color(t.dim).child(this.query ? "No terminal matches" : "No live terminals")))
        .children(list))
      .child(h_flex().h(26).px(14).flex_none().items_center().text_size(10.5).text_color(t.dim).border_t(1).border_color(t.border)
        .child("Enter: go to it · copy: copy its ID · ↑/↓ PgUp/PgDn · Esc: close"));
  }
}
