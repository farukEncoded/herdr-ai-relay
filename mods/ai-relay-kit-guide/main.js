// Part of AI Relay Kit. Set up AI Relay: the relay guide's seven steps (T-010, docs/guide.md) as a form. Opened by the AI Relay panel's
// "Set up AI Relay" card with props { folder }. Each step shows its state, what it means and its one action. Nothing
// changes without a click: a setting is previewed first ('relay config set' without -Yes: the diff) and written only on
// Apply; the sample step makes the throwaway project and opens the Start dialog filled in, where you press Start.
// The helpers (what to run, with which arguments) are in lib.js; this file draws and runs them.

import { View, div } from "gpui-kit";
import { v_flex, h_flex, InputState, Input } from "gpui-base";
import { theme, closeOverlay, openOverlay, props, exec, setShared, settings, home, checking } from "herdr";
import { icon, pill, activeSpace, spaceDir, findRoot, relayPs1 } from "./lib.js";
import {
  GUIDE_STATE, GUIDE_RESULT, runGuide, guideSummary, firstStep, openArgs, checkArgs, configArgs, configReply, undoHint,
  sampleArgs, samplePreset, launcherOverlay,
} from "./lib.js";

export default class AiGuide extends View {
  init(_props, cx) {
    const p = props() ?? {};
    this.folder = p.folder ?? null;
    this.result = null;     // runGuide(): { at, ok, why, steps }
    this.selected = "";
    this.busy = "";         // "check" | "preview" | "apply" | "run" | "sample": one thing at a time
    this.value = InputState.new({ placeholder: "New value" });
    // A diff you haven't applied is for the value it was made with: typing drops it.
    this.value.on("change", (_e, cx) => { if (!this.busy) { this.preview = null; this.error = ""; cx.notify(); } });
    this.reset();
    if (checking()) return;
    cx.spawn(async (cx) => {
      if (!this.folder) {
        // Opened without a project (not by the card): the shown space's, on this computer only.
        const space = activeSpace();
        const dir = space && !space.machine ? spaceDir(space) : null;
        try { this.folder = dir ? (await findRoot(dir)).root : home(); } catch { this.folder = home(); }
      }
      await this.check(cx);
    });
  }

  // What belongs to the selected step only.
  reset() {
    this.preview = null;    // { key, value, reply }: the dry run you can Apply
    this.choice = "";
    this.output = "";       // what a check command printed
    this.message = "";
    this.error = "";
  }

  // Runs the guide again; the panel's card takes over the result.
  async check(cx) {
    this.busy = "check"; cx.notify();
    this.result = await runGuide(relayPs1(), this.folder);
    setShared(GUIDE_RESULT, guideSummary(this.result));
    if (!this.result.steps.some((s) => s.id === this.selected)) this.select(firstStep(this.result.steps), cx);
    this.busy = ""; cx.notify();
  }

  recheck(cx) {
    if (this.busy) return;
    this.reset();
    cx.spawn(async (cx) => this.check(cx));
  }

  select(id, cx) {
    this.selected = id;
    this.reset();
    this.value.set_value("");
    cx.notify();
  }

  step() { return this.result?.steps.find((s) => s.id === this.selected) ?? null; }

  // One program at a time; what it threw or couldn't start with comes back as a failed result.
  async program(cmd, args) {
    try { return await exec(cmd, args, { timeout: 60000 }); } catch (e) { return { code: -1, stdout: "", stderr: String(e?.message ?? e) }; }
  }

  job(cx, what, fn) {
    if (this.busy) return;
    this.busy = what; this.error = ""; this.message = ""; cx.notify();
    cx.spawn(async (cx) => { await fn(cx); this.busy = ""; cx.notify(); });
  }

  // ---------- the actions ----------
  open(a, cx) {
    const args = openArgs(a);
    if (!args) { this.error = `Open it yourself: ${a.url ?? a.path ?? a.command}`; cx.notify(); return; }
    this.job(cx, "run", async () => { await this.program("rundll32", args); });
  }

  copy(text, cx) {
    cx.write_to_clipboard(text);
    this.message = "Copied. Run it in a terminal, then Re-check."; this.error = ""; cx.notify();
  }

  runCheck(a, cx) {
    const args = checkArgs(relayPs1(), this.folder, a.args);
    if (!args) { this.copy(a.command, cx); return; }
    this.job(cx, "run", async () => {
      const r = await this.program("powershell", args);
      this.output = [String(r.stdout ?? "").trimEnd(), String(r.stderr ?? "").trim()].filter(Boolean).join("\n").slice(0, 4000) || `exit code ${r.code}`;
    });
  }

  // The dry run: shows what would change, writes nothing.
  previewSetting(a, cx) {
    const value = this.choice || this.value.value().trim();
    const args = configArgs(relayPs1(), { folder: this.folder, key: a.key, value, apply: false });
    this.preview = null;
    if (!args) { this.error = value ? "That value can't be passed from here (no quotes, no leading -). Use relay config set in a terminal." : "Choose or type a value first."; cx.notify(); return; }
    this.job(cx, "preview", async () => {
      const reply = configReply(await this.program("powershell", args));
      if (reply.errors.length) this.error = reply.errors.join("\n");
      else if (!reply.changed) this.message = reply.notes.join("\n") || "Nothing to change.";
      else if (!reply.canApply) this.error = "No diff to show, so nothing to apply.";
      else this.preview = { key: a.key, value, reply };
    });
  }

  // Writes exactly the key and value whose diff is on screen.
  apply(cx) {
    if (!this.preview || this.busy) return;
    const { key, value } = this.preview;
    const args = configArgs(relayPs1(), { folder: this.folder, key, value, apply: true });
    this.job(cx, "apply", async (cx) => {
      const reply = configReply(await this.program("powershell", args));
      this.preview = null;
      if (!reply.applied && reply.errors.length) { this.error = reply.errors.join("\n"); return; }
      const note = reply.applied ? `Written. To take it back: ${undoHint(key)}` : reply.notes.join("\n") || "Nothing to change.";
      await this.check(cx);
      this.choice = ""; this.value.set_value("");
      this.message = note;
    });
  }

  cancel(cx) { this.preview = null; this.error = ""; this.message = "Nothing was written."; cx.notify(); }

  // The sample project, then the Start dialog filled in. This starts no relay.
  sample(a, cx) {
    const preset = samplePreset(a);
    if (!preset) { this.copy(a.command, cx); return; }
    this.job(cx, "sample", async () => {
      const r = await this.program("powershell", sampleArgs(relayPs1(), preset.folder));
      if (r.code !== 0) { this.error = `Couldn't make the sample: ${String(r.stderr || r.stdout || `exit code ${r.code}`).trim().slice(0, 300)}`; return; }
      openOverlay(launcherOverlay(preset));
      closeOverlay(props().overlay);
    });
  }

  // ---------- pieces ----------
  button(t, id, label, primary, action) {
    const enabled = !this.busy;
    return h_flex().id(id).h(30).px(12).flex_none().items_center().justify_center().rounded(8)
      .border_1().border_color(primary ? t.solid : t.input).bg(primary ? t.solid : t.raised)
      .text_color(primary ? t.solid_foreground : t.foreground).text_size(12.5).font_medium()
      .when(enabled, (el) => el.cursor_pointer().hover((s) => s.opacity(0.88)).on_click(action))
      .when(!enabled, (el) => el.opacity(0.5)).child(label);
  }

  mono(t, id, lines, colors = []) {
    return v_flex().id(id).mt(8).p(8).gap(1).rounded(7).bg(t.background).border(1).border_color(t.border).flex_none()
      .font_family(settings()?.font_family ?? "JetBrains Mono").text_size(11).text_color(t.muted)
      .children(lines.map((line, i) => div().min_w(0).whitespace_normal().when(Boolean(colors[i]), (el) => el.text_color(colors[i])).child(line || " ")));
  }

  row(t, s) {
    const look = GUIDE_STATE[s.state];
    const on = s.id === this.selected;
    return h_flex().id(`step-${s.id}`).h(32).px(8).gap(8).items_center().rounded(7).flex_none().min_w(0)
      .bg(on ? t.raised : t.popover).cursor_pointer().hover((st) => st.bg(t.hover))
      .tooltip(`${s.title}: ${look.label}`)
      .on_click((_e, cx) => { if (!this.busy) this.select(s.id, cx); })
      .child(h_flex().w(14).flex_none().justify_center().text_color(t[look.color]).child(icon(look.icon, 13)))
      .child(div().flex_1().min_w(0).truncate().text_size(12.5).text_color(on ? t.foreground : t.muted).child(s.title));
  }

  actionArea(t, a) {
    const area = v_flex().id("guide-action").pt(12).gap(4);
    if (!a) return area;
    if (a.kind === "config") {
      return area
        .child(div().text_size(12).font_medium().text_color(t.foreground).child(a.label))
        .child(div().text_size(11).text_color(t.dim).child(a.key ?? ""))
        .child(a.choices?.length
          ? h_flex().pt(4).gap(4).flex_wrap().children(a.choices.map((c) => h_flex().id(`choice-${c}`).h(26).px(10).items_center().rounded(6)
              .border(1).border_color(this.choice === c ? t.accent : t.input).bg(this.choice === c ? t.raised : t.background)
              .text_size(12).text_color(this.choice === c ? t.foreground : t.muted).cursor_pointer()
              .on_click((_e, cx) => { if (this.busy) return; this.choice = c; this.preview = null; this.error = ""; this.message = ""; cx.notify(); }).child(c)))
          : Input.new(this.value).mt(4).h(30).px(8).rounded(7).border_1().border_color(t.input).bg(t.background).text_size(12.5).text_color(t.foreground))
        .when(!this.preview, (el) => el.child(h_flex().pt(6).child(this.button(t, "guide-preview", this.busy === "preview" ? "Checking…" : "Preview change", true, (_e, cx) => this.previewSetting(a, cx)))))
        .when(Boolean(this.preview), (el) => el
          .child(this.mono(t, "guide-diff", this.preview.reply.diff, this.preview.reply.diff.map((l) => (l.startsWith("+") ? t.ansi2 : l.startsWith("-") ? t.blocked : null))))
          .children(this.preview.reply.notes.map((n) => div().text_size(11).text_color(t.ansi3).whitespace_normal().child(n)))
          .child(h_flex().pt(6).gap(8)
            .child(this.button(t, "guide-apply", this.busy === "apply" ? "Writing…" : "Apply", true, (_e, cx) => this.apply(cx)))
            .child(this.button(t, "guide-cancel", "Cancel", false, (_e, cx) => this.cancel(cx)))));
    }
    if (a.kind === "open" || a.kind === "link") {
      return area.child(div().text_size(11).text_color(t.dim).whitespace_normal().child(a.url ?? a.path ?? ""))
        .child(h_flex().pt(4).child(this.button(t, "guide-open-target", a.label, true, (_e, cx) => this.open(a, cx))));
    }
    if (a.kind === "check") {
      return area.child(this.mono(t, "guide-command", [a.command]))
        .child(h_flex().pt(4).child(this.button(t, "guide-check", this.busy === "run" ? "Running…" : a.label, true, (_e, cx) => this.runCheck(a, cx))))
        .when(Boolean(this.output), (el) => el.child(this.mono(t, "guide-output", this.output.split(/\r?\n/))));
    }
    if (a.kind === "sample") {
      return area
        .child(div().text_size(11).text_color(t.dim).whitespace_normal().child(`Makes ${a.folder} and opens Start AI relay filled in. The relay starts only when you press Start there. In a terminal it would be:`))
        .child(this.mono(t, "guide-command", [a.command]))
        .child(h_flex().pt(4).child(this.button(t, "guide-sample", this.busy === "sample" ? "Making…" : "Make sample and open Start", true, (_e, cx) => this.sample(a, cx))));
    }
    // copy, and any kind this version doesn't know: the command is yours to run.
    return area.child(div().text_size(12).font_medium().text_color(t.foreground).whitespace_normal().child(a.label))
      .when(Boolean(a.command), (el) => el.child(this.mono(t, "guide-command", [a.command]))
        .child(h_flex().pt(4).child(this.button(t, "guide-copy", "Copy command", true, (_e, cx) => this.copy(a.command, cx)))));
  }

  detail(t) {
    const s = this.step();
    if (!s) return div();
    const look = GUIDE_STATE[s.state];
    return v_flex().gap(3)
      .child(h_flex().gap(8).items_center()
        .child(div().flex_1().min_w(0).text_size(13.5).font_semibold().child(s.title))
        .child(pill(look.label, t[look.color])))
      .children(s.detail.split("\n").map((line) => div().text_size(12).text_color(t.muted).whitespace_normal().child(line)))
      .child(this.actionArea(t, s.action))
      .when(Boolean(this.message), (el) => el.child(div().id("guide-message").pt(8).text_size(12).text_color(t.foreground).whitespace_normal().child(this.message)))
      .when(Boolean(this.error), (el) => el.child(div().id("guide-error").pt(8).text_size(12).text_color(t.blocked).whitespace_normal().child(this.error)));
  }

  render() {
    const t = theme();
    const r = this.result;
    const steps = r?.steps ?? [];
    const done = steps.filter((s) => s.state !== "todo").length;
    return v_flex().id("ai-guide").size_full().min_h(0).p(18).bg(t.popover).text_color(t.foreground).text_size(12.8)
      .child(h_flex().flex_none().gap(9).items_center()
        .child(div().text_color(t.accent).child(icon("sparkles", 18)))
        .child(div().flex_1().min_w(0).text_size(15).font_semibold().child("Set up AI Relay"))
        .when(steps.length > 0, (el) => el.child(div().flex_none().text_size(12).text_color(t.dim).child(`${done} of ${steps.length} done`)))
        .child(div().flex_none().text_size(11).text_color(t.dim).child("Esc")))
      .child(div().flex_none().pt(4).min_w(0).truncate().text_size(11).text_color(t.dim).child(this.folder ? `Project: ${this.folder}` : ""))
      .child(!r
        ? div().flex_1().pt(12).text_size(12).text_color(t.muted).child("Checking… (a few seconds)")
        : !r.ok
          ? v_flex().id("guide-failed").flex_1().min_h(0).pt(12).gap(6)
            .child(div().text_size(12.5).text_color(t.ansi3).child("Couldn't check the set-up."))
            .child(div().text_size(12).text_color(t.muted).whitespace_normal().child(r.why))
            .child(div().text_size(11.5).text_color(t.dim).whitespace_normal().child("'relay guide' in a terminal shows the same steps."))
          : h_flex().flex_1().min_h(0).pt(12).gap(14).items_start()
            .child(v_flex().w(190).flex_none().gap(2).children(steps.map((s) => this.row(t, s))))
            .child(v_flex().id("guide-detail").flex_1().min_w(0).h_full().min_h(0).overflow_y_scrollbar().child(this.detail(t))))
      .child(h_flex().flex_none().pt(14).gap(8).justify_end()
        .child(this.button(t, "guide-recheck", this.busy === "check" ? "Checking…" : "Re-check", false, (_e, cx) => this.recheck(cx)))
        .child(h_flex().id("guide-close").h(30).px(12).items_center().rounded(8).border_1().border_color(t.input).bg(t.raised)
          .text_size(12.5).font_medium().cursor_pointer().hover((s) => s.opacity(0.88))
          .on_click(() => closeOverlay(props().overlay)).child("Close")));
  }
}
