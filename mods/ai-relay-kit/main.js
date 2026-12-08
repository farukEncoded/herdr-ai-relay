// AI Relay Kit panel: the focused space's project as the shared AI protocol sees it
// (.ai/STATE.md, LOG.md, relay/status.json), live, with one-click actions, and the
// "Set up AI relay" screen (setup.js) the first time, until the relay files are installed.
// Docks on the right the first time Herdr sees it; a compact rail when it is narrow.
// Ctrl+Alt+P shows it and gives it the keyboard:
// 1/2/3 continue with Claude/Codex/Antigravity, R relay, H handoff, V review, A commands, Esc back.

import { View, div, svg, image } from "gpui-kit";
import { v_flex, h_flex, ScrollHandle } from "gpui-base";
import { agents, focused, theme, run, shared, setShared, watchFolder, appHome, home, checking, nextCommand, panes, openOverlay, closeOverlay, props, notify, readTextFile, settings } from "herdr";
import {
  AGENTS, AGENT_KEYS, RELAY_ICON, relayIcon, agentIcon, icon, iconButton, pill, tip, roleColor, ago, minutes, relayLine, qualityChip, stageNote, transientNote, runQuality,
  activeSpace, spaceDir, findRoot, readProject, join, baseName, samePath, loadRuns,
  continueWith, setupProtocol, getReview, relayControl, openHandoff, openLauncher, openCommands, AGENT_NAME,
  SHARED_FOCUS, focusPanel, onWindows, MOD,
  notifyPath, parseJson, openModelReport, runModelReport, runScout, runTuner, qualifyId,
  needsYouList, entryNeedsYou, needsYouTip, queueOutcome, laneRows, laneNote, laneOfTask, laneLine, lanesLive, LANE_LIVE,
  morningCard, readMorning, morningDismissed, dismissMorning, openFile, dailyPath, MORNING_ROWS,
  relayPs1, runGuide, latestGuide, guideCard, guideOverlay, GUIDE_RESULT, GUIDE_DISMISSED,
  NOTICES_KEEP, notices, readNoticeSettings, noticeStep, noticesOverlay, noticeTime,
} from "./lib.js";
import { Setup } from "./setup.js";

// "2026-11-25T07:00:00+01:00" -> "07:00" in local time (Herdr's toLocaleTimeString ignores hour/minute options).
const hhmm = (iso) => { const d = new Date(iso); return isNaN(d) ? "" : `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`; };
const kilo = (n) => (n >= 1e6 ? `${(n / 1e6).toFixed(1)}M` : n >= 1000 ? `${Math.round(n / 1000)}k` : String(n));
// "gpt-6.2-astra" -> "astra", "claude-opus-4-6-thinking" -> "opus 4.6", "fable" -> "fable".
const shortModel = (m) => {
  const s = String(m ?? "");
  const gpt = s.match(/^gpt-[\d.]+-(\w+)/); if (gpt) return gpt[1];
  const cl = s.match(/^claude-(\w+)-(\d)-(\d)/); if (cl) return `${cl[1]} ${cl[2]}.${cl[3]}`;
  return s;
};

export default class AiProject extends View {
  init(_props, cx) {
    if (props()?.notices) return this.initNotices(cx);   // the recent notifications, as a dialog (T-012)
    this.key = null;        // space id + folder we last resolved
    this.data = null;       // readProject() result
    this.statusOpen = false;
    this.width = 268;
    this.scroll = ScrollHandle.new();   // the body's position: "Needs you" brings the relay's queue into view
    this.seenFocus = shared(SHARED_FOCUS) ?? 0;
    this.handle = cx.focus_handle();
    this.setup = new Setup();
    this.view = "project";  // or "setup"
    if (checking()) return;
    cx.spawn(async () => { await loadRuns(appHome()); });
    // First run: nothing installed yet -> the setup screen.
    cx.spawn(async (cx) => {
      const r = await this.setup.detect(cx);
      if (r?.ok && !r.installed) { this.view = "setup"; cx.notify(); }
    });
    // pane.go lands here ("focus"); "panel" = Ctrl+Alt+P; "setup" opens the setup screen; others are actions.
    cx.spawn(async (cx) => {
      for (;;) {
        const c = await nextCommand();
        if (c === "focus") { this.handle.focus(); cx.timer.after(30, (cx) => cx.notify()); }
        else if (c === "notices") this.openNotices(cx);   // a click on the digest toast (T-012)
        else if (c === "panel") focusPanel();
        else if (c === "setup") this.openSetup(cx);
        else this.act(c);
        cx.notify();
      }
    });
    // Fallback refresh (remote spaces, reclaimed watches) and the relay's elapsed time / heartbeat.
    cx.timer.every(10000, (cx) => { if (this.data) this.reload(cx); });
    // Relay notifications (D-030): every relay appends to usage/notify.jsonl, whichever project this panel shows.
    // T-012 (noticeStep in lib.js): a toast for what needs you, the rest collected into a digest. Lines already there
    // when Herdr starts are not shown again.
    this.noticeState = null;
    const pollNotify = () => cx.spawn(async (cx) => {
      let text = null;
      try { text = await readTextFile(notifyPath()); } catch { return; }
      const cfg = await readNoticeSettings();
      const before = this.noticeState;
      const r = noticeStep(before, notices(text), Date.now(), cfg);
      this.noticeState = r.state;
      for (const toast of r.toasts) notify(toast);
      if (before?.unread !== r.state.unread || before?.recent.length !== r.state.recent.length) cx.notify();
    });
    pollNotify();
    cx.timer.every(10000, () => pollNotify());
    // The morning card (T-037): the day's roll-up of every project, whichever one this panel shows.
    this.loadMorning(cx);
    cx.timer.every(10000, (cx) => this.loadMorning(cx));
    // The setup card (T-011): the guide runs once here and on Re-check, never on a timer (it starts PowerShell).
    this.checkGuide(cx);
  }

  // 'relay guide -Json' for the shown project (a space on another machine: this computer, no project).
  checkGuide(cx) {
    if (this.guideBusy) return;
    this.guideBusy = true;
    cx.notify();
    cx.spawn(async (cx) => {
      const space = activeSpace();
      const dir = space && !space.machine ? spaceDir(space) : null;
      let folder = home();
      try { if (dir) folder = (await findRoot(dir)).root; } catch { /* keep home */ }
      this.guide = await runGuide(relayPs1(), folder);
      this.guideBusy = false;
      cx.notify();
    });
  }

  // "Set up AI Relay (n of 7 done)" while agents, plans or the sample run is to do; "couldn't check" when the guide
  // fails. Dismiss hides it for good ('relay guide' in a terminal still works).
  guideBox(t, g) {
    const textBtn = (id, ic, label, action) => h_flex().id(id).h(24).px(8).gap(5).items_center().rounded(6)
      .border(1).border_color(t.border).text_size(11.5).text_color(t.muted).cursor_pointer()
      .hover((s) => s.bg(t.hover).text_color(t.foreground)).on_click(action).child(icon(ic, 12)).child(label);
    const open = () => openOverlay(guideOverlay(this.machine ? null : this.data?.root ?? this.root));
    return v_flex().id("guide-card").mx(8).mt(8).p(10).gap(5).rounded(9).bg(t.background).border(1).border_color(t.border).flex_none()
      .child(h_flex().gap(7).items_center()
        .child(div().text_color(g.failed ? t.ansi3 : t.accent).child(icon("sparkles", 13)))
        .child(div().flex_1().min_w(0).text_size(12.5).font_medium().text_color(t.foreground).whitespace_normal().child(g.title)))
      .child(div().id("guide-card-detail").min_w(0).text_size(11).text_color(t.dim).truncate()
        .tooltip((g.failed ? g.why : g.todo.join(", ")) || "No reason given")
        .child(g.failed ? g.why || "No reason given" : `To do: ${g.todo.join(", ")}`))
      .child(h_flex().gap(6).pt(2)
        .child(g.failed
          ? textBtn("guide-recheck", "history", this.guideBusy ? "Checking…" : "Re-check", (_e, cx) => this.checkGuide(cx))
          : textBtn("guide-open", "arrow-right", "Open", open))
        .child(textBtn("guide-dismiss", "x", "Dismiss", (_e, cx) => { setShared(GUIDE_DISMISSED, true); cx.notify(); })));
  }

  // usage/daily, today and yesterday (two small files): redraw only when they changed.
  loadMorning(cx) {
    cx.spawn(async (cx) => {
      const files = await readMorning();
      const sig = JSON.stringify(files);
      if (sig === this.morningSig) return;
      this.morningSig = sig;
      this.morning = files;
      cx.notify();
    });
  }

  async close() { this.watch?.cancel(); }

  // ---------- notifications (T-012) ----------
  // The recent list: its own copy of this mod, in a dialog. It polls and toasts nothing.
  initNotices(cx) {
    this.listOnly = true;
    this.overlay = props()?.overlay;
    this.items = null;
    if (checking()) return;
    const load = () => cx.spawn(async (cx) => {
      let items = [];
      try { items = notices(await readTextFile(notifyPath())).slice(-NOTICES_KEEP).reverse(); } catch { /* no file yet */ }
      this.items = items;
      cx.notify();
    });
    load();
    cx.timer.every(10000, () => load());
  }

  openNotices(cx) {
    if (this.noticeState) this.noticeState = { ...this.noticeState, unread: 0 };
    openOverlay(noticesOverlay());
    cx.notify();
  }

  // The header's button: how many lines arrived since you last opened the list. Nothing while the file is empty.
  noticesButton(t) {
    const s = this.noticeState;
    if (!s?.recent.length) return null;
    return h_flex().id("notices").h(22).px(5).gap(3).items_center().justify_center().rounded(7).flex_none().cursor_pointer()
      .hover((x) => x.bg(t.hover))
      .tooltip(s.unread ? `${s.unread} new notification${s.unread === 1 ? "" : "s"}. Click: the recent list.` : "Recent notifications")
      .on_click((_e, cx) => this.openNotices(cx))
      .child(div().text_color(t.dim).child(icon("list", 13)))
      .when(s.unread > 0, (el) => el.child(div().text_size(10.5).text_color(t.foreground).child(s.unread > 99 ? "99+" : String(s.unread))));
  }

  // Newest first. A row with a terminal focuses it and closes the dialog.
  noticesView(t) {
    const DOT = { error: t.blocked, warning: t.ansi3, success: t.ansi2 };
    const row = (n, i) => v_flex().id(`notice-${i}`).px(14).py(6).gap(2).min_w(0).flex_none().border_b(1).border_color(t.border)
      .when(Boolean(n.terminal), (el) => el.cursor_pointer().hover((s) => s.bg(t.hover))
        .on_click(() => { run("pane.focus", { terminal: n.terminal }); closeOverlay(this.overlay); }))
      .child(h_flex().gap(7).items_center().min_w(0)
        .child(div().size(7).rounded(4).flex_none().bg(DOT[n.level] ?? t.accent))
        .child(div().flex_1().min_w(0).truncate().text_size(12.5).font_medium().text_color(t.foreground).child(String(n.title ?? "AI relay")))
        .when(n.kind === "needs-you", (el) => el.child(pill("needs you", t.ansi3, { h: 14, size: 9, px: 4 })))
        .child(div().flex_none().text_size(10.5).text_color(t.dim).child(noticeTime(n.at))))
      .when(Boolean(n.body), (el) => el.child(div().pl(14).min_w(0).text_size(11.5).text_color(t.muted).whitespace_normal().child(String(n.body))));
    const items = this.items ?? [];
    return v_flex().id("ai-notices").size_full().min_h(0).bg(t.chrome).text_size(13)
      .child(h_flex().px(14).py(10).gap(8).items_center().flex_none().border_b(1).border_color(t.border)
        .child(div().flex_1().text_size(13).font_medium().text_color(t.foreground).child("Recent notifications"))
        .child(iconButton("notices-close", icon("x", 13), "Close", () => closeOverlay(this.overlay), { size: 22 })))
      .child(v_flex().id("notices-list").flex_1().min_h(0).overflow_y_scrollbar()
        .when(!items.length, (el) => el.child(div().px(14).py(10).text_size(12).text_color(t.dim)
          .child(this.items ? "No notifications yet" : "Reading...")))
        .children(items.map(row)));
  }

  // Re-read the project's files; cheap (three small reads).
  reload(cx) {
    const want = this.key, root = this.root, machine = this.machine;
    if (!root) return;
    cx.spawn(async (cx) => {
      const d = await readProject(root, machine);
      if (want !== this.key) return;
      const was = this.data?.setup;
      // Redraw only when something changed (the relay's minutes count as a change).
      const sig = JSON.stringify(d) + (d.relay?.live ? Math.floor(Date.now() / 60000) : "");
      if (sig === this.sig) return;
      this.sig = sig;
      this.data = d;
      if (d.setup !== was) this.startWatch(cx);
      cx.notify();
    });
  }

  // The space or its folder changed: find the project root again.
  resolve(cx, space, dir) {
    const key = `${space?.id}|${dir}`;
    if (key === this.key) return;
    this.key = key;
    this.data = null;
    this.sig = null;
    this.watch?.cancel();
    this.watch = null;
    if (!space || !dir || checking()) { this.root = null; return; }
    this.machine = space.machine;
    cx.spawn(async (cx) => {
      const r = await findRoot(dir, space.machine);
      if (key !== this.key) return;
      this.root = r.root;
      this.reload(cx);
    });
  }

  // Live: watch .ai while it exists (local only; the 10 s timer covers the rest).
  startWatch(cx) {
    this.watch?.cancel();
    this.watch = null;
    const root = this.root, key = this.key;
    if (!root || this.machine || !this.data?.setup) return;
    cx.spawn(async (cx) => {
      while (key === this.key) {
        const w = watchFolder(join(root, ".ai"));
        this.watch = w;
        let paths;
        try { paths = await w; } catch { return; }
        if (key !== this.key || !paths.length) return; // cancelled
        this.reload(cx);
      }
    });
  }

  openSetup(cx) {
    this.view = "setup";
    cx.spawn(async (cx) => this.setup.detect(cx));
    cx.notify();
  }
  closeSetup(cx) {
    this.view = "project";
    this.sig = null;
    if (this.root) this.reload(cx);
    this.checkGuide(cx);   // setup may just have installed or updated the relay
    cx.notify();
  }

  // ---------- actions ----------
  ctx() {
    const space = activeSpace();
    return { space: space?.id, folder: this.data?.root ?? spaceDir(space), machine: space?.machine };
  }
  act(what) {
    const { space, folder, machine } = this.ctx();
    if (!space) return;
    if (AGENTS[what]) return continueWith(what, space, folder);
    if (what === "setup") return setupProtocol(space, folder);
    if (what === "review") return getReview(space, folder);
    if (what === "relay") return openLauncher();
    if (what === "handoff") return openHandoff(folder, "HANDOFF", space);
    if (what === "commands") return openCommands();
    if (["pause", "resume", "stop", "unstop", "overnight"].includes(what)) return relayControl(folder, what, machine).then(() => null);
    if (what === "goto" && this.data?.relay?.terminal) run("pane.focus", { terminal: this.data.relay.terminal });
    // The relay's own tab, where it asks its questions (fix round? queue? timeout?). Relays before 2026-11-22 21:00
    // don't record it: then the newest "AI Relay" tab in this space that still has a terminal.
    if (what === "goto-relay") {
      let term = this.data?.relay?.relayTerminal;
      if (!term) {
        const tabs = (activeSpace()?.tabs ?? []).filter((x) => /^ai relay$/i.test(x.name ?? ""));
        for (const tab of tabs.reverse()) { const p = panes().find((x) => x.tab === tab.id && x.terminal); if (p) { term = p.terminal; break; } }
      }
      if (term) run("pane.focus", { terminal: term });
    }
  }

  key_(e, cx) {
    if (e.modifiers?.control || e.modifiers?.alt || e.modifiers?.platform) return;
    const k = e.key;
    const map = { "1": "claude", "2": "codex", "3": "antigravity", r: "relay", h: "handoff", v: "review", a: "commands" };
    if (k === "escape") {
      const p = focused()?.pane;
      if (p) run("pane.focus", { pane: p });
      cx.stop_propagation();
      return;
    }
    if (map[k] && (this.data?.setup || k === "a")) { this.act(map[k]); cx.stop_propagation(); }
    else if (k === "s" && this.data && !this.data.setup) { this.act("setup"); cx.stop_propagation(); }
  }

  // ---------- pieces ----------
  chip(t) {
    const d = this.data, r = d?.relay;
    const space = activeSpace();
    const working = agents().some((a) => a.space === space?.id && a.status === "working");
    if (!d) return null;
    if (!d.setup) return { text: samePath(d.root, home()) ? "No project" : "Not set up", color: t.dim };
    if (r?.stopping) return { text: "Stopping after this stage", color: t.blocked, dot: true, pulse: true };
    if (r?.pausing) return { text: "Pausing after this stage", color: t.ansi3, dot: true, pulse: true };
    if (r?.state === "paused") return { text: "Paused", color: t.ansi3, dot: true };
    if (r?.state === "running") return { text: "Relay running", color: t.accent, dot: true, pulse: true };
    if (d.active || working) return { text: "Agent active", color: t.working, dot: true, pulse: working };
    return { text: "Idle", color: t.muted, dot: true };
  }

  section(t, id, label, extra) {
    return h_flex().id(id).px(16).pt(12).pb(4).gap(6).items_center().flex_none()
      .child(div().text_size(11).font_medium().text_color(t.dim).child(label))
      .when(Boolean(extra), (el) => el.child(extra));
  }

  actions(t) {
    const w = this.width;
    const size = w < 236 ? 25 : 28;
    const btn = (k) => iconButton(`act-${k}`, agentIcon(k, 15), tip(`Continue with ${AGENTS[k].name}`, k), () => this.act(k), { size, border: true });
    const sep = div().w(1).h(16).mx(2).bg(t.border).flex_none();
    return h_flex().px(8).pt(4).gap(4).items_center().flex_none()
      .children(AGENT_KEYS.map(btn))
      .child(sep)
      .child(iconButton("act-review", icon("review", 15), "Get a review from a different agent", () => this.act("review"), { size }))
      .child(iconButton("act-relay", image(relayIcon()).size(16).flex_none(), tip("Start relay…", "relay"), () => this.act("relay"), { size }))
      .child(iconButton("act-handoff", icon("handoff", 15), tip("Open handoff", "handoff"), () => this.act("handoff"), { size }));
  }

  // A terminal ID (the hc address) as a small chip; a click copies it (T-003). The row itself still focuses the tab.
  // A remote project's IDs get its machine prefix, so the copied address works with hc here.
  idChip(t, bare, key) {
    const id = qualifyId(this.machine, bare);
    const copied = this.copiedId === id;
    return h_flex().id(`tid-${key}`).h(15).px(4).flex_none().items_center().rounded(4).border(1).border_color(t.border)
      .font_family(settings()?.font_family ?? "JetBrains Mono").text_size(9.5).text_color(copied ? t.ansi2 : t.dim)
      .cursor_pointer().hover((st) => st.bg(t.hover).text_color(t.foreground))
      .tooltip(copied ? `Copied ${id}` : `Terminal ${id}: click to copy its ID`)
      .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
      .on_click((_e, cx) => {
        cx.stop_propagation(); cx.write_to_clipboard(id); this.copiedId = id; cx.notify();
        cx.timer.after(1500, (cx) => { if (this.copiedId === id) { this.copiedId = null; cx.notify(); } });
      })
      .child(copied ? "copied" : id);
  }

  // One finished / running / skipped stage: "3 tester [Codex] Sol medium [t1k6] 84k tok · 12m".
  stageRow(t, s, current, kinds = {}) {
    const mark = s.state === "done" ? icon("check", 11) : s.state === "skipped" ? icon("x", 11)
      : div().size(7).rounded(4).bg(t.accent).loop("opacity", { from: 0.35, to: 1, period: 1100 });
    const mins = s.state === "running" && s.started ? Math.floor((Date.now() - Date.parse(s.started)) / 60000) : s.minutes;
    const model = s.here ? "your session" : [s.model !== "default" ? shortModel(s.model) : "", s.effort !== "default" ? s.effort : ""].filter(Boolean).join(" ");
    const use = s.usage ? [s.usage.tokens ? `${kilo(s.usage.tokens)} tok` : "", s.usage.cost ? `$${s.usage.cost.toFixed(2)}` : ""].filter(Boolean).join(" · ") : "";
    // The Quality level and why (T-024). High is the usual one: a narrow panel leaves its pill out unless there is a note.
    const quality = qualityChip(s, t);
    const memNote = stageNote(s, t);   // T-051: "failed: not enough memory" or a low-memory warning
    const showLevel = Boolean(quality) && (quality.level !== "high" || Boolean(quality.note) || this.width >= 360);
    const second = s.secondOpinion === true;
    const lane = Number.isInteger(s.lane) && s.lane >= 1 ? s.lane : 0;   // T-049: a stage that ran in a lane says which
    const tipText = [`Stage ${s.n} · ${s.role}${second ? " (second opinion)" : ""} · ${AGENT_NAME(s.agent)}${s.here ? " (your own session)" : ""}`, lane ? `lane ${lane}` : "", s.label,
      `model ${s.model || "default"} · effort ${s.effort || "default"}`, `${mins ?? 0} min${s.by ? ` · done by ${s.by}` : ""}`,
      quality?.tip ?? "",
      use, s.verdict ? `verdict ${s.verdict}` : "", s.terminal ? `terminal ${qualifyId(this.machine, s.terminal)}` : "",
      Array.isArray(s.cleaned) && s.cleaned.length ? `cleaned up after it: ${s.cleaned.join("; ")}` : "",
      memNote ? `memory: ${memNote.tip}` : "",
      transientNote(s) ?? "",
      Array.isArray(s.switches) && s.switches.length ? `quota fallback:\n${s.switches.join("\n")}` : ""].filter(Boolean).join("\n");
    const cleaned = Array.isArray(s.cleaned) && s.cleaned.length > 0;
    const switched = Array.isArray(s.switches) && s.switches.length > 0;
    return h_flex().id(`stage-${s.n}`).h(22).gap(6).items_center().min_w(0).rounded(5).tooltip(tipText)
      .when(Boolean(s.terminal), (el) => el.cursor_pointer().hover((st) => st.bg(t.hover))
        .on_click(() => run("pane.focus", { terminal: s.terminal })))
      .child(h_flex().w(12).flex_none().justify_center().text_color(s.state === "done" ? t.ansi2 : t.dim).child(mark))
      // At least 14 px, and never wrapped: a long run's stage 40 or 100 stays on one line (T-024 R3).
      .child(div().min_w(14).flex_none().whitespace_nowrap().text_size(11).text_color(t.dim).child(String(s.n)))
      .when(lane > 0, (el) => el.child(div().flex_none().text_size(10).text_color(t.ansi4).child(`L${lane}`)))
      // A stage of a multi-team relay carries its own team and role kind (T-007); older entries use config.kinds.
      .child(pill(s.role ?? "?", roleColor(s.role, t, (s.team ? s.kind : "") || (kinds[s.role] ?? s.roleKind)), { h: 16, size: 10, px: 5 }))
      .when(second, (el) => el.child(div().flex_none().text_size(10).text_color(t.dim).child(this.width >= 360 ? "(second opinion)" : "(2nd)")))
      // A dot on the pill: the relay noted why (its tooltip says it).
      .when(showLevel, (el) => el.child(pill(quality.text, quality.color, { h: 14, size: 9, px: 4, dot: Boolean(quality.note) })
        .id(`quality-${s.n}`).tooltip(quality.tip || `Quality ${quality.text}`)))
      .when(Boolean(memNote), (el) => el.child(pill(this.width >= 360 ? memNote.text : memNote.short, memNote.color, { h: 14, size: 9, px: 4, dot: memNote.warn })
        .id(`memory-${s.n}`).tooltip(memNote.tip)))
      .when(Boolean(AGENTS[s.agent]), (el) => el.child(agentIcon(s.agent, 12)))
      .child(div().flex_1().min_w(0).truncate().text_size(11).text_color(current ? t.foreground : t.muted).child(model))
      .when(s.verdict === "CHANGES_REQUESTED", (el) => el.child(div().flex_none().size(6).rounded(3).bg(t.ansi3)))
      .when(cleaned, (el) => el.child(div().flex_none().text_size(10).text_color(t.ansi3).child("⌫")))
      .when(switched, (el) => el.child(div().flex_none().text_size(10).text_color(t.ansi5).child("↻")))
      .when(Boolean(s.terminal), (el) => el.child(this.idChip(t, s.terminal, `stage-${s.n}`)))
      // A narrow panel leaves the tokens to the tooltip, so the model name is not cut down to two letters (T-003 L3).
      .child(div().flex_none().text_size(10.5).text_color(t.dim)
        .child([this.width >= 360 ? use.split(" · ")[0] : "", `${Math.round(mins ?? 0)}m`].filter(Boolean).join(" · ")));
  }

  // One queued task: state, id, title, and the agents its Relay: line chose. In a queue with several teams (T-007) a
  // task of another team than the run's shows its team, and a blocked one says what it waits for. A task that waits
  // for YOU (T-027) says "needs you" and has its Blocked: text on a second line.
  queueRow(t, q, i, kinds = {}, runTeam = "", lane = "", outcomes = null, live = true) {
    const needs = entryNeedsYou(q);
    // T-052 (D-099): a task that did not get through reads "unfinished" (its own mark and hover line); "not approved" stays for CHANGES_REQUESTED.
    const oc = queueOutcome(q, outcomes, live);
    const unfinished = oc.state === "unfinished" && !needs;
    const blocked = q.state === "blocked" && !needs;   // waits for another task
    const why = needs ? String(q.why ?? "") : "";
    const color = q.state === "done" ? t.ansi2 : q.state === "running" ? t.accent : q.state === "pending" ? t.dim : blocked ? t.blocked : t.ansi3;
    const own = q.kinds && Object.keys(q.kinds).length ? q.kinds : kinds;
    const other = q.team && runTeam && q.team !== runTeam ? q.team : "";
    const deps = [].concat(q.depends ?? []).filter(Boolean);
    const mark = q.state === "done" ? icon("check", 11) : q.state === "running"
      ? div().size(7).rounded(4).bg(t.accent).loop("opacity", { from: 0.35, to: 1, period: 1100 })
      : q.state === "pending" ? div().size(6).rounded(3).border(1).border_color(t.dim) : icon(needs ? "activity" : unfinished ? "history" : blocked ? "pause" : "x", 11);
    const agents = String(q.agents ?? "").split(",").map((p) => p.split("=").map((x) => x.trim())).filter((kv) => kv.length === 2);
    const hover = [`${q.id} · ${q.title}`, unfinished ? `${oc.text || "unfinished"}${q.rounds ? ` · ${q.rounds} fix round(s)` : ""}` : `state: ${q.state}${q.verdict ? ` · ${q.verdict}` : ""}${q.rounds ? ` · ${q.rounds} fix round(s)` : ""}`, lane ? `runs in lane ${lane.slice(1)}` : "",
      q.team ? `team: ${q.team}` : "", deps.length ? `after: ${deps.join(", ")}` : "", q.handoff ? `from handoff ${q.handoff}` : "",
      needs ? (why ? `needs you: ${why}${q.blockedBy ? ` (set by ${q.blockedBy})` : ""}` : "") : unfinished ? "" : q.why ? `${q.state}: ${q.why}` : "",
      q.agents ? `agents: ${q.agents}` : "", q.file ? `.ai/tasks/${q.file}` : ""].filter(Boolean).join("\n");
    const cells = (line) => line
      .child(h_flex().w(12).flex_none().justify_center().text_color(color).child(mark))
      .child(div().flex_none().text_size(11).text_color(q.state === "running" ? t.foreground : t.muted).child(String(q.id ?? "")))
      .when(Boolean(lane), (el) => el.child(div().flex_none().text_size(10).text_color(t.ansi4).child(lane)))
      .when(Boolean(other), (el) => el.child(pill(other, t.ansi4, { h: 14, size: 9, px: 4 })))
      .child(div().flex_1().min_w(0).truncate().text_size(11).text_color(t.dim).child(String(q.title ?? "").replace(q.id, "").trim()))
      .when(needs, (el) => el.child(pill("needs you", t.ansi3, { h: 14, size: 9, px: 4 })))
      .when(unfinished, (el) => el.child(pill("unfinished", t.ansi3, { h: 14, size: 9, px: 4 })))
      // The build roles' agents (the task's team kinds, else status.json config.kinds, D-040; old relays: the
      // executor), or all when few.
      .children(agents.filter(([role]) => (own[role] ?? (role === "executor" ? "build" : "")) === "build" || agents.length <= 2).map(([role, ag]) =>
        AGENTS[ag] ? agentIcon(ag, 12) : div().text_size(10).text_color(t.dim).child(ag)));
    if (!needs) return cells(h_flex().id(`queue-${i}`).h(22).gap(6).items_center().min_w(0).rounded(5).tooltip(hover));
    return v_flex().id(`queue-${i}`).min_w(0).rounded(5).tooltip(hover)
      .child(cells(h_flex().h(22).gap(6).items_center().min_w(0)))
      // Under the id: what to do, cut to one line (the tooltip has all of it).
      .when(Boolean(why), (el) => el.child(div().pl(18).min_w(0).truncate().text_size(11).text_color(t.ansi3).child(why)));
  }

  // "Needs you (N)" above the panel's body while a task waits for you (T-027): it stays in view while you scroll, and
  // a click brings the relay card, which holds the queue, back into view. Nothing when no task waits.
  needsLine(t, r) {
    const list = needsYouList(r);
    if (!list.length) return null;
    const at = hhmm(r.updated);
    return h_flex().id("needs-you").mx(8).mb(2).px(6).h(26).gap(7).items_center().min_w(0).flex_none().rounded(7)
      .bg(t.ansi3 + "1f").cursor_pointer().hover((s) => s.bg(t.hover))
      .tooltip([needsYouTip(list), `${at ? `From the relay's status at ${at}. ` : ""}Click: show the relay's card.`].join("\n"))
      .on_click((_e, cx) => { this.scroll?.scroll_to_item(this.relayRow ?? 0); cx.notify(); })
      .child(pill(`Needs you (${list.length})`, t.ansi3))
      .child(div().flex_1().min_w(0).truncate().text_size(11).text_color(t.foreground)
        .child(list[0].why ? `${list[0].task}: ${list[0].why}` : list[0].task));
  }

  // The morning card (T-037, D-045), at the top of the body: what needs you per project and task (a click opens that
  // project's report), what got done, and the day page. Dismiss hides it for that day's roll-up only.
  morningBox(t, m) {
    const plural = (n, what) => `${n} ${what}${n === 1 ? "" : "s"}`;
    const day = () => openFile(dailyPath(m.date, "md"));
    const textBtn = (id, ic, label, action) => h_flex().id(id).h(24).px(8).gap(5).items_center().rounded(6)
      .border(1).border_color(t.border).text_size(11.5).text_color(t.muted).cursor_pointer()
      .hover((s) => s.bg(t.hover).text_color(t.foreground)).on_click(action).child(icon(ic, 12)).child(label);
    const row = (n, i) => {
      const who = [n.project, n.task].filter(Boolean).join(" · ") + (n.alsoDone ? " (also done)" : "");
      const hover = [[n.project, n.team, n.task].filter(Boolean).join(" · "), n.why,
        n.alsoDone ? "Also listed as done that day: it may be finished by now." : "",
        n.report ? "Click: open the project's report." : ""].filter(Boolean).join("\n");
      return div().id(`morning-need-${i}`).min_w(0).truncate().rounded(4).text_size(11)
        .text_color(n.alsoDone ? t.muted : t.foreground).tooltip(hover)
        .when(Boolean(n.report), (el) => el.cursor_pointer().hover((s) => s.bg(t.hover)).on_click(() => openFile(n.report)))
        .child([who, n.why].filter(Boolean).join(": "));
    };
    const more = m.needs.length - MORNING_ROWS;
    return v_flex().id("morning-card").mx(8).mt(8).p(10).gap(5).rounded(9).bg(t.background).border(1).border_color(t.border).flex_none()
      .child(h_flex().gap(7).items_center()
        .child(div().text_color(t.accent).child(icon("history", 13)))
        .child(div().text_size(12.5).font_medium().text_color(t.foreground).child(m.title))
        .child(div().flex_1())
        .child(div().text_size(10.5).text_color(t.dim).child(m.date)))
      .when(m.needs.length > 0, (el) => el
        .child(h_flex().child(pill(`Needs you (${m.needs.length})`, t.ansi3)))
        .children(m.needs.slice(0, MORNING_ROWS).map(row))
        .when(more > 0, (el2) => el2.child(div().id("morning-more").text_size(11).text_color(t.dim).cursor_pointer()
          .hover((s) => s.text_color(t.foreground)).tooltip("Open the day page").on_click(day).child(`and ${more} more`))))
      .when(m.done > 0, (el) => el.child(div().text_size(11).text_color(t.muted).whitespace_normal()
        .child(`Done: ${plural(m.done, "task")} in ${plural(m.projects, "project")}`)))
      // T-052 (D-099): tasks that did not get through (a STOP, a failed stage) are "unfinished"; "not approved" is only for tasks the judge sent back.
      .when(m.unfinished > 0, (el) => el.child(div().id("morning-unfinished").text_size(11).text_color(t.ansi3).cursor_default()
        .tooltip([...m.unfinishedTasks.slice(0, 8).map((x) => `${[x.project, x.task].filter(Boolean).join(" ")}: ${x.why}`), "Carry on: type `relay resume` in that project's folder."].join("\n"))
        .child(`${plural(m.unfinished, "task")} unfinished`)))
      .when(m.notApproved > 0, (el) => el.child(div().text_size(11).text_color(t.ansi3).child(`${plural(m.notApproved, "task")} not approved`)))
      .child(h_flex().gap(6).pt(2)
        .child(textBtn("morning-open", "handoff", "Open day page", day))
        .child(textBtn("morning-dismiss", "x", "Dismiss", (_e, cx) => { dismissMorning(m.date); cx.notify(); })));
  }

  // Plan usage bars: Claude / Codex 5-hour and weekly, as last saved; Antigravity per model group from its /usage (D-037).
  usageCard(t, u, o) {
    // A window the vendor didn't report (e.g. Claude omits five_hour at times): a dash, never null (null crashes child()).
    const bar = (label, w) => {
      if (!w || typeof w.used !== "number") return h_flex().gap(6).items_center().tooltip(`${label}: not reported this time`)
        .child(div().w(34).flex_none().text_size(10.5).text_color(t.dim).child(label))
        .child(div().flex_1().text_size(10.5).text_color(t.dim).child("–"));
      const pct = Math.max(0, Math.min(100, Math.round(w.used)));
      const color = pct >= 90 ? t.blocked : pct >= 70 ? t.ansi3 : t.ansi2;
      const reset = w.resets ? Date.parse(w.resets) - Date.now() : NaN;
      return h_flex().gap(6).items_center().min_w(0).tooltip(`${label}: ${pct}% used${isNaN(reset) ? "" : reset > 0 ? `, resets in ${minutes(reset)}` : ", reset since"}`)
        .child(div().w(34).flex_none().text_size(10.5).text_color(t.dim).child(label))
        .child(h_flex().flex_1().h(5).rounded(3).bg(t.border)
          .child(div().h(5).rounded(3).bg(color).flex_basis(0).flex_grow(Math.max(pct, 1)))
          .child(div().h(5).flex_basis(0).flex_grow(Math.max(100 - pct, 0.01))))
        .child(div().w(30).flex_none().text_size(10.5).text_color(pct >= 90 ? t.blocked : t.muted).child(`${pct}%`))
        .child(div().w(40).flex_none().text_size(10).text_color(t.dim).child(isNaN(reset) || reset <= 0 ? "" : `↻ ${ago(reset)}`));
    };
    // The quota planner's line under an agent (D-029): reserve and safe-until (Claude/Codex), outages (Antigravity).
    const hhmm = (iso) => { const d = new Date(iso); return isNaN(d) ? "" : `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`; };
    const note = (text, color, tip) => div().text_size(10.5).text_color(color ?? t.dim).truncate().tooltip(tip ?? text).child(text);
    const plannerLine = (key) => {
      const x = o?.[key];
      if (key === "antigravity") {
        const outs = Array.isArray(o?.antigravity) ? o.antigravity : [];
        if (!outs.length) return note(o ? "No outages seen" : "Doesn't report usage; outages show here");
        const grp = (m) => (m === "other" ? "Claude/GPT" : m === "gemini" ? "Gemini" : m);
        const names = outs.map((q) => q.unknown ? `${grp(q.model)} (reset unknown, checked again ${hhmm(q.until)})` : `${grp(q.model)} until ${hhmm(q.until)}`).join(", ");
        return note(`Out: ${names}`, t.ansi3, `Out of quota (the relay switches models or agents): ${names}`);
      }
      if (!x) return div();
      const cap = key === "claude" ? ` · reserve ${100 - Math.round(x.cap)}% kept for you` : "";
      if (x.out) return note(`Out until ${hhmm(x.out)} · other agents take its stages`, t.blocked);
      if (x.safeUntil === "over") return note(`Over ${Math.round(x.cap)}%: new stages go to other agents${cap}`, t.ansi3,
        key === "claude" ? "Claude is past the relay's share of its 5-hour limit; the rest is kept for your own Claude chats (the reviewer may still use it up to 90%)." : undefined);
      if (x.safeUntil && x.safeUntil !== "ok") return note(`Safe until ~${hhmm(x.safeUntil)} at this pace${cap}`, t.muted);
      return note(`Safe at this pace${cap}`, t.dim);
    };
    // Antigravity: one quota per model group (Gemini; Claude and GPT), each with its own 5-hour and weekly window.
    const agyBars = (data) => {
      if (!data) return div().text_size(10.5).text_color(t.dim).child("No data yet (read from agy /usage when a relay runs)");
      const group = (name, g) => !g ? null : v_flex().gap(2)
        .child(div().text_size(10).text_color(t.dim).child(name))
        .children([["5 h", g.fiveHour], ["week", g.week]].filter(([, w]) => w && !w.disabled).map(([l, w]) => bar(l, w)));
      return v_flex().gap(3).children([group("Gemini", data.gemini), group("Claude/GPT", data.other)].filter(Boolean));
    };
    const vendor = (key, data) => v_flex().gap(3)
      .child(h_flex().gap(6).items_center()
        .child(agentIcon(key, 12))
        .child(div().flex_1().text_size(11.5).text_color(t.foreground).child(AGENT_NAME(key) + (data?.plan ? ` · ${data.plan}` : "")))
        .child(div().text_size(10).text_color(t.dim).child(data?.at ? `as of ${ago(Date.now() - Date.parse(data.at))}` : "")))
      .child(key === "antigravity" ? agyBars(data)
        : data ? v_flex().gap(2).child(bar("5 h", data.fiveHour)).child(bar("week", data.week))
        : div().text_size(10.5).text_color(t.dim).child("No data yet (updates when a relay runs it)"))
      .child(plannerLine(key));
    // OpenCode on OpenRouter: this period's paid budget against the paced share (weekly by default).
    const openrouter = () => {
      const b = o?.opencode?.budget;
      const head = h_flex().gap(6).items_center().child(agentIcon("opencode", 12))
        .child(div().flex_1().text_size(11.5).text_color(t.foreground).child("OpenCode · OpenRouter"));
      if (!b) return v_flex().gap(3).child(head).child(note("Budget shows once a relay has run"));
      const pct = b.allowedNow > 0 ? Math.max(0, Math.min(100, Math.round(100 * b.used / b.allowedNow))) : 100;
      const color = !b.paidOk ? t.blocked : pct >= 75 ? t.ansi3 : t.ansi2;
      const outs = Array.isArray(o?.opencode?.out) && o.opencode.out.length ? ` · out: ${o.opencode.out.join(", ")}` : "";
      return v_flex().gap(3).child(head)
        .child(h_flex().gap(6).items_center().min_w(0)
          .tooltip(`Paid models may spend $${b.allowedNow} by now (${b.pace} share of the $${b.limit} ${b.reset ?? ""} limit); free models always go on.`)
          .child(div().w(34).flex_none().text_size(10.5).text_color(t.dim).child("paid"))
          .child(h_flex().flex_1().h(5).rounded(3).bg(t.border)
            .child(div().h(5).rounded(3).bg(color).flex_basis(0).flex_grow(Math.max(pct, 1)))
            .child(div().h(5).flex_basis(0).flex_grow(Math.max(100 - pct, 0.01))))
          .child(div().w(70).flex_none().text_size(10.5).text_color(t.muted).child(`$${Number(b.used).toFixed(2)}/${b.allowedNow}`)))
        .child(note(b.paidOk ? `Paid OK this ${b.pace === "daily" ? "day" : "week"}; free models first${outs}` : `Paid paused until next ${b.pace === "daily" ? "day" : "week"}; free models go on${outs}`,
          b.paidOk ? t.dim : t.ansi3));
    };
    return v_flex().mx(8).mt(8).p(10).gap(8).rounded(9).bg(t.background).border(1).border_color(t.border).flex_none()
      .children(["claude", "codex", "antigravity"].map((k) => vendor(k, u?.[k])))
      .child(openrouter());
  }

  // Model report summary (D-030): what the weekly report found, Open, and Apply for the safe suggestions.
  modelsCard(t, rep) {
    const btn = (id, ic, label, action) => h_flex().id(id).h(24).px(8).gap(5).items_center().rounded(6)
      .border(1).border_color(t.border).text_size(11.5).text_color(t.muted).cursor_pointer()
      .hover((s) => s.bg(t.hover).text_color(t.foreground)).on_click(action).child(icon(ic, 12)).child(label);
    const busy = this.reportBusy;
    const refresh = (apply) => {
      if (this.reportBusy) return;
      this.reportBusy = apply ? "Applying…" : "Updating…";
      this.sig = null;   // the next 10-second reload redraws with the fresh report
      runModelReport(apply).finally(() => { this.reportBusy = null; this.sig = null; });
    };
    const head = rep
      ? `${rep.stages} stage${rep.stages === 1 ? "" : "s"} in ${rep.days} days · $${Number(rep.cost ?? 0).toFixed(2)} · ${hhmm(rep.at)} ${new Date(rep.at).toDateString().slice(4, 10)}`
      : "No report yet (made weekly, or click Update)";
    const sugg = rep?.suggestions ?? [];
    return v_flex().mx(8).mt(8).p(10).gap(6).rounded(9).bg(t.background).border(1).border_color(t.border).flex_none()
      .child(div().text_size(11).text_color(t.muted).truncate().tooltip(head).child(head))
      .child(sugg.length
        ? v_flex().gap(2).children(sugg.slice(0, 3).map((s, i) => div().id(`sugg-${i}`).text_size(10.5).text_color(t.foreground).truncate().tooltip(s).child(`• ${s}`)))
        : div().text_size(10.5).text_color(t.dim).child(rep ? "No suggestions" : ""))
      .child(sugg.length > 3 ? div().text_size(10.5).text_color(t.dim).child(`+${sugg.length - 3} more in the report`) : div())
      .child(h_flex().gap(6).items_center()
        .child(btn("rep-open", "activity", "Open report", () => openModelReport()))
        .child(btn("rep-update", "history", busy ?? "Update", () => refresh(false)))
        .when(Boolean(rep?.safe), (el) => el.child(btn("rep-apply", "check", `Apply ${rep.safe} safe`, () => refresh(true)))));
  }

  // Model scout (D-032): per role the first choice and the top three; proposals with Accept / Dismiss.
  scoutCard(t, s) {
    const short = (id) => String(id ?? "").replace(/^[^/]+\//, "").replace(/:free$/, " (free)");
    const btn = (id, label, action, primary) => h_flex().id(id).h(22).px(7).items_center().rounded(6)
      .border(1).border_color(t.border).text_size(11).text_color(primary ? t.foreground : t.muted).cursor_pointer()
      .hover((st) => st.bg(t.hover).text_color(t.foreground)).on_click(action).child(label);
    const act = (args) => { this.sig = null; runScout(args).finally(() => { this.sig = null; }); };
    const roleRow = (role) => {
      const r = s.roles?.[role]; if (!r) return div();
      const tip = [`${role}: first ${r.first ?? "-"} (${r.firstScore ?? "no score"})`, ...r.top.map((x) => `${x.id}: ${x.q ?? "-"}${x.measured != null ? ` (measured ${x.measured})` : ""}${x.free ? ", free" : x.cost != null ? `, ~$${x.cost}/stage` : ""}`),
        r.trial ? `trial model: ${r.trial}` : ""].filter(Boolean).join("\n");
      return h_flex().id(`scout-${role}`).gap(6).items_center().min_w(0).tooltip(tip)
        .child(pill(role, roleColor(role, t), { h: 16, size: 10, px: 5 }))
        .child(div().flex_1().min_w(0).truncate().text_size(10.5).text_color(t.muted).child(`${short(r.first)} · best: ${r.top.slice(0, 2).map((x) => short(x.id)).join(", ")}`));
    };
    return v_flex().mx(8).mt(6).p(10).gap(5).rounded(9).bg(t.background).border(1).border_color(t.border).flex_none()
      .child(h_flex().gap(6).items_center()
        .child(div().flex_1().text_size(11).text_color(t.muted).tooltip(`Sources:\n${(s.sources ?? []).join("\n")}`).child(`Model scout · ${hhmm(s.at)} · ${s.queued} to measure`))
        .child(btn("scout-run", "Refresh", () => act([]))))
      .children(["tester", "executor", "reviewer"].map(roleRow))
      .children((s.proposals ?? []).map((p, i) => v_flex().id(`prop-${i}`).gap(3).mt(2).p(6).rounded(6).bg(t.raised)
        .child(div().text_size(10.5).text_color(t.foreground).whitespace_normal().child(`${p.role}: ${short(p.model)} instead of ${short(p.from)}`))
        .child(div().text_size(10).text_color(t.dim).whitespace_normal().child(`${p.basis}${p.auto ? " · would apply by itself once measured" : ""}`))
        .child(h_flex().gap(6)
          .child(btn(`prop-ok-${i}`, "Accept", () => act(["--accept", `${p.role}:${p.model}`]), true))
          .child(btn(`prop-no-${i}`, "Dismiss 30 days", () => act(["--dismiss", `${p.role}:${p.model}`]))))));
  }

  // Selection tuner (D-035): what built each kind of task best, and proposals with Accept / Dismiss.
  tunerCard(t, s) {
    const btn = (id, label, action, primary) => h_flex().id(id).h(22).px(7).items_center().rounded(6)
      .border(1).border_color(t.border).text_size(11).text_color(primary ? t.foreground : t.muted).cursor_pointer()
      .hover((st) => st.bg(t.hover).text_color(t.foreground)).on_click(action).child(label);
    const act = (args) => { this.sig = null; runTuner(args).finally(() => { this.sig = null; }); };
    return v_flex().mx(8).mt(6).p(10).gap(5).rounded(9).bg(t.background).border(1).border_color(t.border).flex_none()
      .child(h_flex().gap(6).items_center()
        .child(div().flex_1().text_size(11).text_color(t.muted)
          .tooltip("Learns per task kind which model does the job best for the least. Applies only safe changes by itself; undo one with tools\\selection-tuner.ps1 -Rollback <id>.")
          .child(`Selection tuner · ${hhmm(s.at)} · ${s.labelled} labelled stages${s.applied ? ` · ${s.applied} applied today` : ""}`))
        .child(btn("tuner-run", "Refresh", () => act([]))))
      .children((s.worked ?? []).map((w, i) => div().id(`tw-${i}`).text_size(10.5).text_color(t.muted).truncate().tooltip(w).child(w)))
      .when(!(s.worked ?? []).length, (el) => el.child(div().text_size(10.5).text_color(t.dim).child("Learns once labelled tasks have run.")))
      .children((s.proposals ?? []).map((p, i) => v_flex().id(`tprop-${i}`).gap(3).mt(2).p(6).rounded(6).bg(t.raised)
        .child(div().text_size(10.5).text_color(t.foreground).whitespace_normal().child(`${p.kind} ${p.role}: ${p.to}`))
        .child(div().text_size(10).text_color(t.dim).whitespace_normal().child(p.reason))
        .child(h_flex().gap(6)
          .child(btn(`tprop-ok-${i}`, "Accept", () => act(["-Accept", p.id]), true))
          .child(btn(`tprop-no-${i}`, "Dismiss 30 days", () => act(["-Dismiss", p.id]))))));
  }

  // The lanes of a run that uses them (T-049, D-077): a header ("Lanes", and "2 lanes running" when more than one works) and
  // one row per lane: its mark, L<k>, the task, the stage's role and agent. A task held for room says it waits.
  lanesBlock(t, r) {
    const rows = laneRows(r);
    const note = laneNote(r);
    const row = (l) => {
      const s = l.stage;
      const live = LANE_LIVE.includes(l.state);
      const color = live ? t.accent : l.state === "merged" ? t.ansi2 : l.state === "held" ? t.dim : t.ansi3;
      const mark = live ? div().size(7).rounded(4).bg(t.accent).loop("opacity", { from: 0.35, to: 1, period: 1100 })
        : l.state === "merged" ? icon("check", 11) : l.state === "held" ? div().size(6).rounded(3).border(1).border_color(t.dim) : icon("x", 11);
      return h_flex().id(`lane-${l.lane}-${l.task}`).h(22).gap(6).items_center().min_w(0).rounded(5).tooltip(laneLine(l))
        .child(h_flex().w(12).flex_none().justify_center().text_color(color).child(mark))
        .child(div().flex_none().text_size(11).text_color(t.ansi4).child(l.lane >= 1 ? `L${l.lane}` : "wait"))
        .child(div().flex_none().text_size(11).text_color(live ? t.foreground : t.muted).child(l.task))
        .when(live && Boolean(s?.role), (el) => el.child(pill(s.role, roleColor(s.role, t, (r.config?.kinds ?? {})[s.role]), { h: 16, size: 10, px: 5 })))
        .when(live && Boolean(AGENTS[s?.agent]), (el) => el.child(agentIcon(s.agent, 12)))
        .child(div().flex_1().min_w(0).truncate().text_size(11).text_color(t.dim)
          .child(live ? (s?.round > 0 ? `fix round ${s.round}` : String(s?.label ?? "")) : l.state === "held" ? "waits for a lane" : l.state));
    };
    return v_flex().gap(1)
      .child(h_flex().gap(6).items_center()
        .child(div().text_size(10.5).text_color(t.dim).child("Lanes"))
        .when(Boolean(note), (el) => el.child(pill(note, t.accent, { h: 14, size: 9, px: 4 }))))
      .children(rows.map(row));
  }

  relayCard(t, r) {
    // A Pause or Stop click takes effect between stages: show it at once ("pausing/stopping after this stage").
    const stateText = r.stopping ? "Stopping after this stage" : r.pausing ? "Pausing after this stage"
      : { running: "Running", waiting: "Needs you", paused: "Paused", finished: "Finished", stopped: "Stopped", lost: "Not responding" }[r.state] ?? r.state;
    const stateColor = r.stopping ? t.blocked : r.pausing ? t.ansi3
      : { running: t.accent, waiting: t.ansi3, paused: t.ansi3, finished: t.muted, stopped: t.dim, lost: t.dim }[r.state] ?? t.dim;
    const stages = Array.isArray(r.stages) ? r.stages : [];
    const queue = Array.isArray(r.queue) ? r.queue.filter(Boolean) : [];
    const done = stages.filter((s) => s.state === "done").length;
    const total = r.plannedMax ? (r.verdict === "APPROVED" || !r.live ? stages.length : r.plannedMax) : 0;
    const elapsed = r.relayStarted ? minutes((r.live ? Date.now() : Date.parse(r.updated)) - Date.parse(r.relayStarted)) : "";
    const tok = stages.reduce((a, s) => a + (s.usage?.tokens ?? 0), 0);
    const cost = stages.reduce((a, s) => a + (s.usage?.cost ?? 0), 0);
    const verdict = r.verdict === "APPROVED" ? pill("APPROVED", t.ansi2) : r.verdict ? pill("CHANGES REQUESTED", t.ansi3) : null;
    const textBtn = (id, ic, label, action, danger) => h_flex().id(id).h(24).px(8).gap(5).items_center().rounded(6)
      .border(1).border_color(t.border).text_size(11.5).text_color(t.muted).cursor_pointer()
      .hover((s) => s.bg(t.hover).text_color(danger ? t.blocked : t.foreground))
      .on_click(action).child(icon(ic, 12)).child(label);
    return v_flex().mx(8).mt(8).p(10).gap(7).rounded(9).bg(t.background).border(1).border_color(t.border).flex_none()
      .child(h_flex().gap(7).items_center()
        .child(image(relayIcon()).size(15).flex_none())
        .child(div().text_size(12.5).font_medium().text_color(t.foreground).child("Relay"))
        .child(pill(stateText, stateColor, { dot: r.live, pulse: r.state === "running" }))
        .when(Boolean(r.overnight), (el) => el.child(div().id("relay-night").tooltip([
            "Overnight: no questions, all agent permissions skipped, keeps going on its own.",
            r.nightBranch ? `Branch: ${r.nightBranch} (never pushed)` : "",
            r.until === "done" ? "No time limit: until nothing worthwhile is left" : r.until ? `No new task after ${hhmm(r.until)}` : "",
            r.maxCycles > 0 ? `Cycle ${r.cycle || 1} of ${r.maxCycles}` : r.queueMode ? "No cycle limit" : "",
            "Morning report: .ai/relay/overnight-report.md"].filter(Boolean).join("\n"))
          .child(pill(`Overnight · ${[r.until === "done" ? "until done" : r.until ? `until ${hhmm(r.until)}` : "",
            r.queueMode && r.maxCycles > 0 ? `${r.cycle || 1}/${r.maxCycles} cycles` : ""].filter(Boolean).join(" · ") || "on"}`, t.ansi4))))
        .child(div().flex_1())
        .when(Boolean(r.relayTerminal), (el) => el.child(this.idChip(t, r.relayTerminal, "relay")))
        .when(r.live, (el) => el.child(r.state === "waiting" || !r.terminal
          ? iconButton("relay-goto", icon("arrow-right", 13), "Go to the AI Relay tab", () => this.act("goto-relay"), { size: 22 })
          : iconButton("relay-goto", icon("arrow-right", 13), "Go to this stage's tab", () => this.act("goto"), { size: 22 }))))
      .child(h_flex().id("relay-line").gap(6).items_center().min_w(0).tooltip(relayLine(r))
        .child(div().flex_none().text_size(12).text_color(t.foreground).child(`Stage ${r.stage}`))
        .when(Boolean(r.role), (el) => el.child(pill(r.role, roleColor(r.role, t))))
        .when(Boolean(AGENTS[r.agent]), (el) => el.child(agentIcon(r.agent, 13)))
        .when(Boolean(r.agent), (el) => el.child(div().truncate().text_size(12).text_color(t.muted).child(AGENT_NAME(r.agent)))))
      .child(h_flex().gap(6).items_center().min_w(0)
        .child(div().flex_1().min_w(0).truncate().text_size(11.5).text_color(t.dim)
          .child([r.round > 0 ? `fix round ${r.round}/${r.maxRounds}` : r.label, r.live && r.started ? ago(Date.now() - Date.parse(r.started)).replace("now", "<1m") : ""].filter(Boolean).join(" · ")))
        .when(Boolean(verdict), (el) => el.child(verdict)))
      // Why the relay stopped, when an error ended it.
      .when(Boolean(r.error), (el) => el.child(h_flex().id("relay-error").gap(6).p(6).rounded(6).bg(t.blocked + "1f")
        .cursor_pointer().on_click(() => this.act("goto-relay")).tooltip("Open the AI Relay tab for the details")
        .child(div().text_color(t.blocked).child(icon("x", 12)))
        .child(div().flex_1().min_w(0).whitespace_normal().text_size(11).text_color(t.foreground).child(`Stopped by an error: ${String(r.error).slice(0, 220)}`))))
      // The question the relay is waiting on, in its tab.
      .when(r.state === "waiting" && Boolean(r.waiting), (el) => el.child(h_flex().id("relay-waiting").gap(6).p(6).rounded(6)
        .bg(t.ansi3 + "1f").cursor_pointer().on_click(() => this.act("goto-relay")).tooltip("Open the AI Relay tab to answer")
        .child(div().text_color(t.ansi3).child(icon("activity", 12)))
        .child(div().flex_1().min_w(0).whitespace_normal().text_size(11).text_color(t.foreground).child(r.waiting))))
      // A queue that paused because tasks wait for you: what to do, then Resume (T-027).
      .when(r.state === "paused" && Boolean(r.waiting) && needsYouList(r).length > 0, (el) => el.child(h_flex().id("relay-paused-why").gap(6).p(6).rounded(6)
        .bg(t.ansi3 + "1f").tooltip(String(r.waiting))
        .child(div().text_color(t.ansi3).child(icon("activity", 12)))
        .child(div().flex_1().min_w(0).whitespace_normal().text_size(11).text_color(t.foreground).child(String(r.waiting).slice(0, 320)))))
      // Progress and totals: "3 of up to 13 stages · 1 h 12 min · 412k tok · $1.80".
      .when(stages.length > 0, (el) => el.child(div().text_size(11).text_color(t.dim).whitespace_normal()
        .child([queue.length ? `${queue.filter((q) => q.state === "done").length} of ${queue.length} tasks done · ${done} stages`
          : `${done} of ${total ? (r.verdict === "APPROVED" || !r.live ? total : `up to ${total}`) : stages.length} stages done`,
          elapsed, tok ? `${kilo(tok)} tokens` : "", cost ? `$${cost.toFixed(2)} Claude` : ""].filter(Boolean).join(" · "))))
      // Queue mode: one row per task with its agents, then the stages of the current (or last) task.
      .when(queue.length > 0, (el) => el.child(v_flex().gap(1)
        .child(div().text_size(10.5).text_color(t.dim).child(`Queue · task ${Math.max(1, queue.findIndex((q) => q.id === r.currentTask) + 1 || queue.filter((q) => q.state !== "pending").length)} of ${queue.length}`))
        .children(queue.map((q, i) => this.queueRow(t, q, i, r.config?.kinds ?? {}, r.config?.team ?? "", laneOfTask(r, q.id), r.queueOutcomes ?? null, Boolean(r.live))))))
      // Parallel lanes (T-049): one row per lane, and "2 lanes running" while more than one works. Nothing without lanes.
      .when(laneRows(r).length > 0, (el) => el.child(this.lanesBlock(t, r)))
      .when(stages.length > 0, (el) => el.child(v_flex().gap(1)
        .children((queue.length ? stages.filter((s) => s.task === (r.currentTask || stages[stages.length - 1].task)) : stages)
          .map((s) => this.stageRow(t, s, s.n === r.stage && r.live, r.config?.kinds ?? {})))))
      // What this run was started with.
      .when(Boolean(r.config), (el) => el.child(div().id("relay-config").text_size(10.5).text_color(t.dim).truncate()
        .tooltip([r.config.team ? `team: ${r.config.team} (judge: ${r.config.judge})` : "", `stages: ${r.config.stages}`, `fix loop: ${r.config.loop} (max ${r.maxRounds})`, `effort: ${r.config.effort}`,
          `model: ${r.config.model}`, r.config.here ? `your session: ${r.config.here}` : "", `stage timeout: ${r.timeoutMin} min`,
          r.config.askEachRound ? "asks before each fix round" : ""].filter(Boolean).join("\n"))
        .child(`${r.config.team ? `team ${r.config.team} · ` : ""}effort ${r.config.effort} · model ${r.config.model}${r.config.here ? ` · you: ${r.config.here}` : ""}`)))
      .when(r.live, (el) => el.child(h_flex().gap(6).pt(1)
        .child(r.state === "paused"
          ? textBtn("relay-resume", "play", "Resume", () => this.act("resume"))
          : r.pausing
            ? textBtn("relay-resume", "play", "Don't pause", () => this.act("resume"))
            : textBtn("relay-pause", "pause", "Pause", () => this.act("pause")))
        .child(r.stopping && lanesLive(r) > 0
          // T-049 (T-047 O6): once lanes run, a Stop can't be taken back (the lanes keep their own STOP), so no button.
          ? h_flex().id("relay-stop-final").h(24).px(8).gap(5).items_center().rounded(6).border(1).border_color(t.border).text_size(11.5).text_color(t.dim)
            .tooltip("Lanes are running: a Stop can't be taken back now. Each lane ends its stage, then the relay stops (branches are kept).")
            .child(icon("stop", 12)).child("Stop is final")
          : r.stopping
          ? textBtn("relay-unstop", "play", "Don't stop", () => this.act("unstop"))
          : textBtn("relay-stop", "stop", "Stop", () => this.act("stop"), true))
        // Switch this running relay to overnight mode, or change an overnight relay's limits: opens a small box
        // (Run until a time / until done, Cycles); the relay picks it up within seconds, also mid-question.
        // Relays started before "Make overnight" existed (their status has no 'overnight' field) never read the
        // request: show why instead of a button that does nothing.
        .child(r.overnight === undefined
          ? h_flex().id("relay-night-old").h(24).px(8).gap(5).items_center().rounded(6).border(1).border_color(t.border)
            .text_size(11.5).text_color(t.dim).opacity(0.7)
            .tooltip("This relay started before 'Make overnight' existed, so it can't switch. Start it again (or a new relay) to use overnight mode.")
            .child(icon("history", 12)).child("Overnight n/a")
          : h_flex().id("relay-night-btn").h(24).px(8).gap(5).items_center().rounded(6)
          .border(1).border_color(t.ansi4).text_size(11.5).text_color(t.ansi4).cursor_pointer().hover((s) => s.bg(t.hover))
          .on_click(() => openOverlay({ mod: MOD.overnight, kind: "dialog", width: 520, height: 500,
            props: { folder: this.data?.root, overnight: Boolean(r.overnight), until: r.until, maxCycles: r.maxCycles, queue: Boolean(r.queueMode), ...runQuality(r) } }))
          .tooltip(r.overnight ? "Change when this overnight relay stops (a time, a cycle count, or until done)."
            : "Make this relay run unattended: choose until when (a time, cycles, or until done). No more questions, ALL agent permissions " +
              "skipped from the next stage on, a new git branch, the watchdog. The agent already running keeps its own mode.")
          .child(icon("history", 12)).child(r.overnight ? "Limits" : "Make overnight"))));
  }

  notSetUp(t, d) {
    const isHome = samePath(d.root, home()) || d.root === "~";
    return v_flex().mx(8).mt(10).p(12).gap(8).rounded(10).bg(t.background).border(1).border_color(t.border).flex_none()
      .child(h_flex().gap(7).items_center().text_color(t.accent).child(icon("sparkles", 15))
        .child(div().text_size(12.5).font_medium().text_color(t.foreground).child(isHome ? "No project here" : "Not set up yet")))
      .child(div().text_size(12).text_color(t.muted).whitespace_normal().child(isHome
        ? "This space is in your home folder. Open a project folder to use the AI protocol."
        : "This project isn't set up for the AI protocol. Claude adds .ai/ (state, handoff, decisions, log) so every agent shares one memory."))
      .when(!isHome, (el) => el.child(h_flex().id("setup").h(30).px(12).gap(7).items_center().justify_center().rounded(8)
        .bg(t.solid).text_color(t.solid_foreground).text_size(12.5).font_medium().cursor_pointer()
        .hover((s) => s.opacity(0.88)).tooltip("Starts Claude with: set up the protocol")
        .on_click(() => this.act("setup"))
        .child(agentIcon("claude", 14)).child("Set up protocol")));
  }

  full(t) {
    const d = this.data;
    const rows = [];
    // The morning card is about every project, so it shows whatever this panel holds. No roll-up: no row.
    const morning = morningCard(this.morning, morningDismissed());
    if (morning) rows.push(this.morningBox(t, morning));
    // The setup card (T-011), also about this computer rather than this project. Nothing to do: no row.
    // Not before the relay files are installed: the setup screen comes first.
    const guide = this.setup.info && !this.setup.info.installed ? null
      : guideCard(latestGuide(this.guide, shared(GUIDE_RESULT)), shared(GUIDE_DISMISSED));
    if (guide) rows.push(this.guideBox(t, guide));
    if (!d) {
      rows.push(div().px(16).pt(8).text_size(12).text_color(t.dim).child(this.root || !activeSpace() ? (activeSpace() ? "Reading…" : "No space open") : "Reading…"));
      return rows;
    }
    if (!d.setup) { rows.push(this.notSetUp(t, d)); return rows; }
    rows.push(this.actions(t));
    // The relay files are older than this kit (it was updated): offer the update.
    if (this.setup.outdated) rows.push(h_flex().id("kit-update").mx(8).mt(8).px(10).h(28).gap(7).items_center().rounded(7)
      .bg(t.accent + "1f").cursor_pointer().on_click((_e, cx) => this.openSetup(cx))
      .child(div().text_color(t.accent).child(icon("sparkles", 13)))
      .child(div().flex_1().text_size(11.5).text_color(t.foreground).child("Relay files can be updated: open setup")));
    this.relayRow = rows.length;
    if (d.relay) rows.push(this.relayCard(t, d.relay));
    rows.push(this.section(t, "sec-usage", "Plan usage"));
    rows.push(this.usageCard(t, d.usage, d.outlook));
    rows.push(this.section(t, "sec-models", "Models"));
    rows.push(this.modelsCard(t, d.report));
    if (d.scout) rows.push(this.scoutCard(t, d.scout));
    if (d.tuning) rows.push(this.tunerCard(t, d.tuning));

    // Next: the first five items of STATE's ## Next.
    rows.push(this.section(t, "sec-next", "Next"));
    const next = d.next.slice(0, 5);
    if (!next.length) rows.push(div().px(16).text_size(12).text_color(t.dim).child("Nothing listed"));
    next.forEach((text, i) => rows.push(h_flex().id(`next-${i}`).mx(8).px(8).h(24).gap(8).items_center().rounded(6).flex_none()
      .hover((s) => s.bg(t.hover)).tooltip(text)
      .child(div().w(10).flex_none().text_size(11).text_color(t.dim).child(String(i + 1)))
      .child(div().flex_1().min_w(0).truncate().text_size(12.5).text_color(i === 0 ? t.foreground : t.muted).child(text))));

    // Status: two lines until opened.
    if (d.status.length) {
      const open = this.statusOpen;
      rows.push(this.section(t, "sec-status", "Status",
        div().id("status-toggle").text_color(t.dim).cursor_pointer().hover((s) => s.text_color(t.foreground))
          .on_click((_e, cx) => { this.statusOpen = !open; cx.notify(); })
          .child(icon(open ? "chevron-down" : "chevron-right", 11))));
      const shown = open ? d.status : d.status.slice(0, 2);
      shown.forEach((text, i) => rows.push(div().id(`status-${i}`).mx(16).py(1).text_size(12).text_color(t.muted)
        .when(!open, (el) => el.truncate().tooltip(text)).when(open, (el) => el.whitespace_normal())
        .child(text)));
      if (!open && d.status.length > 2) rows.push(div().id("status-more").mx(16).text_size(11).text_color(t.dim).cursor_pointer()
        .hover((s) => s.text_color(t.foreground)).on_click((_e, cx) => { this.statusOpen = true; cx.notify(); })
        .child(`+${d.status.length - 2} more`));
    }

    // Recent: the last four LOG lines.
    rows.push(this.section(t, "sec-recent", "Recent"));
    if (!d.log.length) rows.push(div().px(16).text_size(12).text_color(t.dim).child("No sessions logged yet"));
    const now = Date.now();
    d.log.forEach((l, i) => rows.push(h_flex().id(`log-${i}`).mx(8).px(8).h(26).gap(7).items_center().rounded(6).flex_none()
      .hover((s) => s.bg(t.hover)).tooltip(`${l.sig} · ${l.role} · ${l.task}\n${l.summary}`)
      .child(l.tool ? agentIcon(l.tool, 14) : div().size(14).flex_none().rounded(4).bg(t.border))
      .child(div().flex_none().text_size(11).text_color(roleColor(l.role, t)).child(l.role))
      .child(div().flex_1().min_w(0).truncate().text_size(12).text_color(t.muted).child(l.summary))
      .child(div().flex_none().text_size(11).text_color(t.dim).child(l.at ? ago(now - l.at) : ""))));
    if (d.blockers.length && !/^none\b/i.test(d.blockers[0])) {
      rows.push(this.section(t, "sec-block", "Blockers"));
      d.blockers.slice(0, 3).forEach((text, i) => rows.push(div().id(`block-${i}`).mx(16).py(1).truncate().tooltip(text)
        .text_size(12).text_color(t.blocked).child(text)));
    }
    rows.push(div().h(10).flex_none());
    return rows;
  }

  rail(t, chip) {
    const d = this.data;
    const btn = (id, content, label, what) => iconButton(id, content, label, () => this.act(what), { size: 28 });
    return v_flex().items_center().gap(4).py(8)
      .child(div().id("rail-chip").size(28).flex().items_center().justify_center()
        .tooltip(`${baseName(d?.root ?? "") || "AI Project"} · ${chip?.text ?? "…"}`)
        .child(div().size(8).rounded(4).bg(chip?.color ?? t.dim).when(Boolean(chip?.pulse), (el) => el.loop("opacity", { from: 0.35, to: 1, period: 1100 }))))
      .when(Boolean(d?.setup), (el) => el
        .children(AGENT_KEYS.map((k) => btn(`rail-${k}`, agentIcon(k, 15), tip(`Continue with ${AGENTS[k].name}`, k), k)))
        .child(btn("rail-relay", image(relayIcon()).size(16).flex_none(), tip("Start relay…", "relay"), "relay"))
        .child(btn("rail-handoff", icon("handoff", 15), tip("Open handoff", "handoff"), "handoff"))
        .when(Boolean(d.relay?.live), (el) => el.child(d.relay.state === "paused" || d.relay.pausing
          ? btn("rail-resume", icon("play", 14), "Resume relay", "resume")
          : btn("rail-pause", icon("pause", 14), "Pause relay", "pause"))))
      .when(Boolean(d && !d.setup), (el) => el.child(btn("rail-setup", icon("sparkles", 15), "Set up protocol", "setup")));
  }

  render(cx) {
    const t = theme();
    if (this.listOnly) return this.noticesView(t);
    const space = activeSpace();
    this.resolve(cx, space, spaceDir(space));
    const ask = shared(SHARED_FOCUS) ?? 0;
    if (ask !== this.seenFocus) { this.seenFocus = ask; cx.timer.after(60, (cx) => { this.handle.focus(); cx.notify(); }); }
    const focusedNow = this.handle.is_focused();
    const chip = this.chip(t);
    const narrow = this.width < 160;
    const root = v_flex().id("ai-project").size_full().min_h(0).bg(t.chrome).border_t(1).border_color(focusedNow ? t.accent : t.border)
      .text_size(13).track_focus(this.handle).on_key_down((e, cx) => this.key_(e, cx))
      .on_size_change((size, cx) => { if (Math.abs(size.width - this.width) > 1) { this.width = size.width; cx.notify(); } });
    if (this.view === "setup") return root.child(v_flex().id("setup-body").flex_1().min_h(0).overflow_y_scrollbar()
      .children(this.setup.render(t, cx, { home: home(), onClose: (_e, cx) => this.closeSetup(cx) })));
    if (narrow) return root.child(this.rail(t, chip));
    const name = this.data?.setup ? baseName(this.data.root) : space?.name ?? "";
    const needs = this.needsLine(t, this.data?.relay);
    const bell = this.noticesButton(t);
    return root
      .child(h_flex().px(16).pt(14).pb(5).h(41).gap(8).items_center().flex_none()
        .child(div().text_size(11.5).font_medium().text_color(t.dim).flex_none().child("Project"))
        .child(div().flex_1().min_w(0).truncate().text_size(12).font_medium().text_color(t.foreground).child(name))
        .when(Boolean(chip), (el) => el.child(pill(chip.text, chip.color, { dot: chip.dot, pulse: chip.pulse })))
        .when(Boolean(bell), (el) => el.child(bell))
        .child(iconButton("ai-commands", icon("command", 13), tip("AI commands", "commands"), () => this.act("commands"), { size: 22 }))
        .when(onWindows(), (el) => el.child(iconButton("ai-setup", icon("sparkles", 13), "Set up AI relay (install, update, remove)", (_e, cx) => this.openSetup(cx), { size: 22 }))))
      .when(Boolean(needs), (el) => el.child(needs))
      .child(v_flex().id("ai-body").flex_1().min_h(0).overflow_y_scrollbar().track_scroll(this.scroll).children(this.full(t)))
      .when(focusedNow, (el) => el.child(div().flex_none().px(16).py(5).border_t(1).border_color(t.border).text_size(10.5).text_color(t.dim)
        .child("1 2 3 continue · R relay · H handoff · Esc")));
  }
}
