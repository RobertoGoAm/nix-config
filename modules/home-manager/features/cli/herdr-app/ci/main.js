import { View, div } from "gpui-kit";
import { v_flex, h_flex, Scrollbar, v_virtual_list, VirtualListScrollHandle } from "gpui-base";
import { run, exec, theme, settings, props, checking, nextCommand, window, shared, spaces, notify } from "herdr";

const IDLE_MS = 60000;
const BUSY_MS = 15000;
const DETAIL_MS = 8000;
const LOG_MS = 4000;
const STALE_MS = 30000;
const CONFIRM_MS = 5000;

const rowHeight = (size) => Math.ceil(size * 1.7);

const age = (when) => {
  const t = Date.parse(when ?? "");
  if (!Number.isFinite(t)) return "";
  const m = Math.floor((Date.now() - t) / 60000);
  if (m < 1) return "now";
  if (m < 60) return `${m}m`;
  if (m < 1440) return `${Math.floor(m / 60)}h`;
  return `${Math.floor(m / 1440)}d`;
};

const took = (s) => {
  if (s == null || !Number.isFinite(Number(s))) return "";
  s = Math.round(Number(s));
  if (s < 60) return `${s}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m ${s % 60}s`;
  return `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m`;
};

const ACTIVE = new Set(["running", "pending", "created", "scheduled", "waiting"]);
const active = (status) => ACTIVE.has(status);

const mark = (t, status) => {
  if (status === "success") return { text: "✓", color: t.done };
  if (status === "failed") return { text: "✗", color: t.blocked };
  if (status === "running") return { text: "●", color: t.working };
  if (active(status)) return { text: "○", color: t.working };
  if (status === "manual") return { text: "▸", color: t.accent };
  return { text: "–", color: t.dim };
};

async function helper(args, timeout = 90000) {
  const r = await exec("ci-review", args, { timeout });
  let answer = null;
  try { answer = JSON.parse(r.stdout || "null"); } catch { answer = null; }
  if (r.code !== 0 || !answer || answer.error) {
    throw new Error(answer?.error || r.stderr.trim().split("\n").pop() || `ci-review ${args[0]} failed`);
  }
  return answer;
}

function colourRuns(raw) {
  const runs = [];
  let colour = null, bold = false, col = 0, last = 0;
  const add = (text) => {
    if (!text) return;
    let s = "";
    for (const ch of text) {
      if (ch === "\t") { const w = 4 - (col % 4); s += " ".repeat(w); col += w; } else { s += ch; col++; }
    }
    runs.push({ text: s, colour, bold });
  };
  for (const m of raw.matchAll(/\x1b\[([0-9;]*)m/g)) {
    add(raw.slice(last, m.index));
    last = m.index + m[0].length;
    for (const c of (m[1] || "0").split(";").map(Number)) {
      if (c === 38 || c === 48) break;
      if (c === 0) { colour = null; bold = false; }
      else if (c === 1) bold = true;
      else if (c === 22) bold = false;
      else if (c === 39) colour = null;
      else if (c >= 30 && c <= 37) colour = c - 30;
      else if (c >= 90 && c <= 97) colour = c - 82;
    }
  }
  add(raw.slice(last));
  return runs;
}

const STAMP = /^\d{4}-\d\d-\d\dT[\d:.]+Z (?:\d\d[OE]\+? )?/;
const STRONG = /##\[error\]|\x1b\[(?:1;)?(?:31|91)m|\bERROR\b|^\s*(?:error|fatal)\b|\bFAIL(?:ED|URE)?\b|✗|✘|×|Traceback|panicked|Exception:/;

/**
 * A job's log as rows: forge timestamps, GitLab's section markers and
 * carriage-return redraws gone; GitHub's ##[group] lines become headers. A row
 * is an error when it carries the usual markers or is printed in red.
 */
function logRows(text) {
  const rows = [];
  for (let line of String(text ?? "").replace(/\r\n/g, "\n").split("\n")) {
    line = line.replace(STAMP, "").replace(/\x1b\[0K/g, "");
    const section = /section_(start|end):\d+:[^\s\r]+\r?/.exec(line);
    if (section) {
      if (section[1] === "end") continue;
      line = line.replace(section[0], "");
      if (!line.trim()) continue;
      rows.push({ kind: "group", raw: line });
      continue;
    }
    if (line.includes("\r")) line = line.split("\r").filter((s) => s.length).pop() ?? "";
    if (line.startsWith("##[endgroup]")) continue;
    if (line.startsWith("##[group]")) { rows.push({ kind: "group", raw: line.slice(9) }); continue; }
    rows.push({ kind: STRONG.test(line) ? "error" : "line", raw: line.replace(/^##\[error\]/, "") });
  }
  while (rows.length && !rows[rows.length - 1].raw.trim()) rows.pop();
  for (const r of rows) {
    r.runs = colourRuns(r.raw);
    r.text = r.runs.map((x) => x.text).join("");
  }
  return rows;
}

const FILTERS = [
  { id: "all", label: "All", test: () => true },
  { id: "mine", label: "Mine", test: (p) => p.mine },
  { id: "branch", label: "Default branch", test: (p, list) => p.branch === list.default_branch },
  { id: "requests", label: "Requests", test: (p) => p.mr != null },
];

const GROUPS = [
  { id: "running", label: "Running", test: (p) => active(p.status) },
  { id: "failed", label: "Failed", test: (p) => p.status === "failed" },
  { id: "done", label: "Done", test: (p) => !active(p.status) && p.status !== "failed" },
];

const PIPE_HINTS = "n e move · i open log · h list · N E pipeline · f filter · a all runs · r retry job · R retry failed · x cancel · p play · o browser · y copy url · ctrl-r refresh";
const LOG_HINTS = "n e move · ctrl-d/u page · gg G · ]e [e error · / search · ]s [s match · < > sideways · h back · r retry · o browser";
const LIST_HINTS = "n e move · i open · f filter · a latest or all runs · esc back";

export default class Ci extends View {
  init(_props, cx) {
    const p = props() ?? {};
    this.folder = p.folder ?? null;
    this.space = p.space ?? "";
    this.scope = p.scope ?? this.space;
    this.handle = cx.focus_handle();
    this.scroll = VirtualListScrollHandle.new();
    this.list = null;
    this.listError = null;
    this.listAt = 0;
    this.detail = null;
    this.detailError = null;
    this.detailAt = 0;
    this.mode = "pipeline";
    this.side = "main";
    this.pick = 0;
    this.jpick = 0;
    this.job = null;
    this.rows = [];
    this.cur = 0;
    this.hoff = 0;
    this.logError = null;
    this.logAt = 0;
    this.truncated = false;
    this.query = "";
    this.searching = false;
    this.prefix = null;
    this.confirm = null;
    this.busy = null;
    this.flash = null;
    this.filter = 0;
    this.token = 0;
    this.logToken = 0;
    if (checking()) return;
    this.filter = Math.max(0, FILTERS.findIndex((f) => f.id === this.stored(`filter:${this.scope}`, "all")));
    this.history = this.stored(`history:${this.scope}`, false);
    this.pid = this.stored(`sel:${this.scope}`, null);
    this.known = this.stored(`known:${this.scope}`, null);
    try { this.handled = Number(localStorage.getItem(`handled:${this.scope}`)) || 0; } catch { this.handled = 0; }
    this.loadList(cx);
    cx.timer.every(3000, (cx) => this.tick(cx));
    cx.spawn(async (cx) => {
      for (;;) {
        const c = await nextCommand();
        if (c === "focus") {
          this.handle.focus();
          this.takeRequest(cx);
          if (Date.now() - this.listAt > STALE_MS) this.loadList(cx, true);
        }
        cx.notify();
      }
    });
  }

  stored(key, fallback) {
    try { return JSON.parse(localStorage.getItem(key) ?? "null") ?? fallback; } catch { return fallback; }
  }

  store(key, value) {
    try { localStorage.setItem(key, JSON.stringify(value)); } catch {}
  }

  say(text, error = false) { this.flash = { text, error, at: Date.now() }; }

  /** Polls faster while something runs; the open log follows along when the cursor is at its end. */
  tick(cx) {
    this.takeRequest(cx);
    const now = Date.now();
    const running = (this.list?.pipelines ?? []).some((p) => active(p.status));
    if (now - this.listAt > (running ? BUSY_MS : IDLE_MS)) this.loadList(cx, true);
    const d = this.detail;
    if (d && active(d.pipeline.status) && now - this.detailAt > DETAIL_MS) this.loadDetail(cx, true);
    const j = this.openJob();
    if (this.mode === "log" && j && active(j.status) && now - this.logAt > LOG_MS) this.loadLog(cx, true);
  }

  /** A pipeline asked for from the MRs tab: by its id, its URL, or the newest one for a commit. */
  requested() {
    const s = shared("ci.open");
    if (!s || s.space !== this.space || (s.folder && s.folder !== this.folder) || !(s.at > this.handled)) return null;
    const id = s.pipeline ?? String(s.url ?? "").match(/\/(?:pipelines|runs)\/(\d+)/)?.[1];
    return id ? { id: String(id), at: s.at } : s.sha ? { sha: s.sha, at: s.at } : null;
  }

  takeRequest(cx) {
    const r = this.requested();
    if (!r) return;
    if (r.sha && !this.list) return;
    this.handled = r.at;
    try { localStorage.setItem(`handled:${this.scope}`, String(r.at)); } catch {}
    const id = r.id ?? this.list.pipelines.find((p) => p.sha === r.sha)?.id;
    if (id) { this.side = "main"; this.openPipeline(cx, id); }
    else this.say(`No pipeline for ${r.sha.slice(0, 8)} among the latest ${this.list.pipelines.length}.`);
    cx.notify();
  }

  /**
   * The pipelines shown: only the latest run of each request or branch (and of
   * each workflow there, on GitHub), as an older run, failed or not, says
   * nothing any more once a newer one exists; every run with `a`.
   */
  shown() {
    const all = this.list?.pipelines ?? [];
    if (this.history) return all;
    const seen = new Set();
    return all.filter((p) => {
      const key = `${p.mr != null ? `mr:${p.mr}` : `ref:${p.branch ?? p.ref}`}|${p.workflow ?? ""}`;
      if (seen.has(key)) return false;
      seen.add(key);
      return true;
    });
  }

  visible() {
    const list = this.list;
    if (!list) return [];
    const f = FILTERS[this.filter];
    const runs = this.shown();
    return GROUPS.flatMap((g) => runs.filter((p) => g.test(p) && f.test(p, list)));
  }

  /** Announces a pipeline of mine that finishes, or a failed one on the default branch; the first list only learns. */
  announce(list) {
    const before = this.known;
    this.known = Object.fromEntries(list.pipelines.map((p) => [p.id, p.status]));
    this.store(`known:${this.scope}`, this.known);
    if (!before || checking()) return;
    const project = String(list.project ?? "").split("/").pop();
    const tab = this.ownTab();
    for (const p of list.pipelines) {
      const was = before[p.id];
      if (!was || !active(was) || active(p.status)) continue;
      const mine = p.mine;
      const main = p.branch === list.default_branch && p.status === "failed";
      if (!mine && !main) continue;
      notify({
        title: `${project}: ${p.status === "success" ? "passed" : p.status} · ${p.mr != null ? this.ref(p.mr) : p.branch ?? p.ref}`,
        body: `${p.title ?? ""}${p.duration ? ` · ${took(p.duration)}` : ""}`,
        level: p.status === "failed" ? "warning" : "info",
        action: tab ? { name: "tab.select", args: { id: tab.id } } : undefined,
      });
    }
  }

  ownTab() {
    const tabs = spaces().find((x) => x.id === this.space)?.tabs ?? [];
    const name = `CI · ${String(this.folder ?? "").split("/").filter(Boolean).pop()}`;
    return tabs.find((x) => x.name === name) ?? tabs.find((x) => x.name.startsWith("CI · ")) ?? null;
  }

  ref(n) { return `${this.list?.forge === "github" ? "#" : "!"}${n}`; }

  loadList(cx, quiet = false) {
    if (!this.folder || this.fetching) return;
    this.fetching = true;
    if (!quiet) this.listAt = this.listAt || 0;
    cx.spawn(async (cx) => {
      let retry = false;
      try {
        const list = await helper(["list", this.folder]);
        this.list = list;
        this.listError = null;
        this.listAt = Date.now();
        this.announce(list);
        const shown = list.pipelines.find((p) => p.id === this.pid);
        if (!shown && !this.detail) {
          const first = this.visible()[0];
          if (first) this.openPipeline(cx, first.id);
        } else if (shown && !this.detail && !this.loadingDetail) {
          this.loadDetail(cx);
        } else if (shown && this.detail?.pipeline.id === shown.id && shown.status !== this.detail.pipeline.status) {
          this.loadDetail(cx, true);
        }
        this.pick = Math.max(0, this.visible().findIndex((p) => p.id === this.pid));
      } catch (e) {
        const repo = (shared("space.repos") ?? {})[this.space]?.path;
        if (/no origin|no folder/.test(String(e.message)) && repo && repo !== this.folder) {
          this.folder = repo;
          retry = true;
        } else {
          this.listError = String(e.message ?? e);
        }
      } finally {
        this.fetching = false;
        if (retry) this.loadList(cx);
        cx.notify();
      }
    });
  }

  openPipeline(cx, id) {
    if (this.pid !== id) { this.jpick = 0; this.job = null; this.mode = "pipeline"; this.rows = []; }
    this.pid = id;
    this.side = "main";
    this.store(`sel:${this.scope}`, id);
    this.pick = Math.max(0, this.visible().findIndex((p) => p.id === id));
    this.loadDetail(cx);
  }

  loadDetail(cx, quiet = false) {
    if (this.pid == null) return;
    const token = ++this.token;
    const id = this.pid;
    if (!quiet) this.loadingDetail = true;
    cx.spawn(async (cx) => {
      try {
        const detail = await helper(["show", this.folder, id]);
        if (token !== this.token) return;
        const keep = this.jobs()[this.jpick]?.id;
        this.detail = detail;
        this.detailError = null;
        this.detailAt = Date.now();
        const jobs = this.jobs();
        let at = keep ? jobs.findIndex((j) => j.id === keep) : -1;
        if (at < 0 && !keep) at = jobs.findIndex((j) => j.status === "failed");
        this.jpick = Math.max(0, at);
      } catch (e) {
        if (token !== this.token) return;
        this.detailError = String(e.message ?? e);
      } finally {
        if (token === this.token) this.loadingDetail = false;
        cx.notify();
      }
    });
    cx.notify();
  }

  jobs() { return (this.detail?.stages ?? []).flatMap((s) => s.jobs); }

  openJob() { return this.jobs().find((j) => j.id === this.job) ?? null; }

  openLog(cx, job) {
    if (!job) return;
    if (this.job !== job.id) { this.rows = []; this.cur = 0; this.hoff = 0; this.query = ""; }
    this.job = job.id;
    this.mode = "log";
    this.loadLog(cx);
  }

  loadLog(cx, quiet = false) {
    const job = this.openJob();
    if (!job) return;
    const token = ++this.logToken;
    if (!quiet) this.loadingLog = true;
    cx.spawn(async (cx) => {
      try {
        const v = this.view();
        const following = !this.rows.length || (v && v.last >= this.rows.length - 2) || this.cur >= this.rows.length - 1;
        const answer = await helper(["log", this.folder, job.id]);
        if (token !== this.logToken) return;
        const first = !this.rows.length;
        this.rows = logRows(answer.text);
        this.truncated = answer.truncated;
        this.logError = null;
        this.logAt = Date.now();
        if (first) {
          const e = this.rows.findIndex((r) => r.kind === "error");
          this.go(e >= 0 ? e : Math.max(0, this.rows.length - 1), "jump");
        } else if (following && active(job.status)) {
          this.go(this.rows.length - 1);
        }
      } catch (e) {
        if (token !== this.logToken) return;
        this.logError = String(e.message ?? e);
      } finally {
        if (token === this.logToken) this.loadingLog = false;
        cx.notify();
      }
    });
    cx.notify();
  }

  view() {
    const rh = rowHeight(settings().font_size);
    const h = this.scroll.viewport_size().height;
    if (!h) return null;
    const first = Math.ceil(Math.abs(this.scroll.offset().y) / rh);
    const count = Math.max(1, Math.floor(h / rh));
    return { first, last: first + count - 1, count };
  }

  /** scroll_to_item brings a row to its nearest edge, so going down it asks for the row that will be last. */
  setTop(top, v = this.view()) {
    top = Math.max(0, Math.min(top, this.rows.length - 1));
    if (!v || top < v.first) this.scroll.scroll_to_item(top, "top");
    else if (top > v.first) this.scroll.scroll_to_item(Math.min(this.rows.length - 1, top + v.count - 1), "top");
  }

  /** Scrolls only near an edge, as nvim's scrolloff; "jump" centres a row that is off screen. */
  reveal(i, how) {
    const v = this.view();
    if (!v) { this.scroll.scroll_to_item(i, "center"); return; }
    const margin = Math.min(3, Math.floor((v.count - 1) / 2));
    if (i >= v.first + margin && i <= v.last - margin) return;
    if (how === "jump" && (i < v.first || i > v.last)) { this.scroll.scroll_to_item(i, "center"); return; }
    this.setTop(i < v.first + margin ? i - margin : i - v.count + 1 + margin, v);
  }

  go(i, how) {
    if (!this.rows.length) return;
    this.cur = Math.max(0, Math.min(this.rows.length - 1, i));
    this.reveal(this.cur, how);
  }

  seek(dir, test) {
    for (let i = this.cur + dir; i >= 0 && i < this.rows.length; i += dir) {
      if (test(this.rows[i])) { this.go(i, "jump"); return true; }
    }
    return false;
  }

  page() { return Math.max(4, Math.floor((this.height || 600) / rowHeight(settings().font_size) / 2)); }

  pageBy(dir) {
    const v = this.view();
    const n = this.page();
    if (v) this.setTop(Math.min(this.rows.length - v.count, v.first + dir * n), v);
    this.cur = Math.max(0, Math.min(this.rows.length - 1, this.cur + dir * n));
    if (!v) this.reveal(this.cur);
  }

  matches(r) { return this.query && r.text.toLowerCase().includes(this.query.toLowerCase()); }

  confirmed(what, text) {
    if (this.confirm?.what === what && Date.now() - this.confirm.at < CONFIRM_MS) { this.confirm = null; return true; }
    this.confirm = { what, at: Date.now() };
    this.say(text);
    return false;
  }

  act(cx, label, args, done) {
    if (this.busy) return;
    this.busy = label;
    cx.spawn(async (cx) => {
      try {
        await helper(args);
        this.say(done);
        this.loadDetail(cx, true);
        this.loadList(cx, true);
      } catch (e) {
        this.say(String(e.message ?? e), true);
      } finally {
        this.busy = null;
        cx.notify();
      }
    });
    cx.notify();
  }

  targetJob() { return this.mode === "log" ? this.openJob() : this.jobs()[this.jpick] ?? null; }

  retryJob(cx) {
    const j = this.targetJob();
    if (!j) { this.say("Pick a job to retry."); return; }
    if (active(j.status)) { this.say(`${j.name} is still ${j.status}.`); return; }
    if (!this.confirmed(`retry:${j.id}`, `Press r again to run ${j.name} again.`)) return;
    this.act(cx, `Retrying ${j.name}…`, ["retry", this.folder, j.id], `${j.name} queued again.`);
  }

  retryAll(cx) {
    const p = this.detail?.pipeline;
    if (!p) return;
    if (!this.jobs().some((j) => j.status === "failed" || j.status === "canceled")) { this.say("Nothing failed to run again."); return; }
    if (!this.confirmed(`retry-all:${p.id}`, "Press R again to run every failed job again.")) return;
    this.act(cx, "Retrying failed jobs…", ["retry-all", this.folder, p.id], "Failed jobs queued again.");
  }

  cancel(cx) {
    const p = this.detail?.pipeline;
    if (!p) return;
    if (!active(p.status)) { this.say("It isn't running."); return; }
    if (!this.confirmed(`cancel:${p.id}`, "Press x again to cancel the whole pipeline.")) return;
    this.act(cx, "Cancelling…", ["cancel", this.folder, p.id], "Cancelled.");
  }

  play(cx) {
    const j = this.targetJob();
    if (!j || j.status !== "manual") { this.say("Pick a manual job (▸) to start it."); return; }
    if (!this.confirmed(`play:${j.id}`, `Press p again to start ${j.name}.`)) return;
    this.act(cx, `Starting ${j.name}…`, ["play", this.folder, j.id], `${j.name} started.`);
  }

  url() {
    const j = this.mode === "log" ? this.openJob() : this.side === "main" ? this.jobs()[this.jpick] : null;
    if (this.side === "list") return this.visible()[this.pick]?.url ?? null;
    return j?.url ?? this.detail?.pipeline.url ?? null;
  }

  stepPipeline(cx, dir) {
    const all = this.visible();
    if (!all.length) return;
    const at = all.findIndex((p) => p.id === this.pid);
    const next = all[((at < 0 ? 0 : at + dir) + all.length) % all.length];
    this.openPipeline(cx, next.id);
  }

  searchKey(e, cx) {
    if (e.key === "escape") { this.searching = false; this.query = ""; }
    else if (e.key === "enter") {
      this.searching = false;
      if (!this.seek(1, (r) => this.matches(r)) && !this.seek(-1, (r) => this.matches(r))) this.say(`No "${this.query}" in this log.`);
    } else if (e.key === "backspace") this.query = this.query.slice(0, -1);
    else if (e.key_char && e.key_char.length === 1 && !e.modifiers.control && !e.modifiers.platform) this.query += e.key_char;
    cx.stop_propagation();
    cx.notify();
  }

  key(e, cx) {
    if (this.searching) { this.searchKey(e, cx); return; }
    const m = e.modifiers;
    if (m.platform || m.alt) return;
    const named = e.key.length > 1 && e.key !== "space";
    const k = m.control ? `ctrl-${e.key}` : named ? e.key : (e.key_char ?? e.key);
    const prefix = this.prefix;
    this.prefix = null;
    let handled = true;
    const list = this.visible();
    const jobs = this.jobs();
    if (prefix === "]" || prefix === "[") {
      const dir = prefix === "]" ? 1 : -1;
      if (this.mode === "log" && k === "e") { if (!this.seek(dir, (r) => r.kind === "error")) this.say("No more errors that way."); }
      else if (this.mode === "log" && k === "s") { if (!this.seek(dir, (r) => this.matches(r))) this.say(this.query ? "No more matches that way." : "Search with / first."); }
      else handled = false;
    } else if (prefix === "g" && k === "g") {
      if (this.side === "list") this.pick = 0; else if (this.mode === "log") this.go(0); else this.jpick = 0;
    } else if (k === "]" || k === "[" || k === "g") this.prefix = k;
    else if (k === "ctrl-r") { this.loadList(cx); this.loadDetail(cx, true); if (this.mode === "log") this.loadLog(cx, true); this.say("Refreshing…"); }
    else if (k === "a") {
      this.history = !this.history;
      this.store(`history:${this.scope}`, this.history);
      this.pick = Math.max(0, this.visible().findIndex((p) => p.id === this.pid));
      this.say(this.history ? "Showing every run." : "Showing the latest run of each request and branch.");
    } else if (k === "f") {
      this.filter = (this.filter + 1) % FILTERS.length;
      this.store(`filter:${this.scope}`, FILTERS[this.filter].id);
      this.pick = Math.max(0, this.visible().findIndex((p) => p.id === this.pid));
      this.say(`Showing: ${FILTERS[this.filter].label}`);
    } else if (k === "N") this.stepPipeline(cx, 1);
    else if (k === "E") this.stepPipeline(cx, -1);
    else if (k === "o") { const u = this.url(); if (u) exec("open", [u]).catch(() => {}); }
    else if (k === "y") { const u = this.url(); if (u) { cx.write_to_clipboard(u); this.say(`Copied ${u}`); } }
    else if (k === "escape") {
      this.confirm = null; this.flash = null;
      if (this.side === "list") this.side = "main";
      else if (this.mode === "log") this.mode = "pipeline";
    } else if (this.side === "list") {
      if (k === "n" || k === "down") this.pick = Math.min(list.length - 1, this.pick + 1);
      else if (k === "e" || k === "up") this.pick = Math.max(0, this.pick - 1);
      else if (k === "G") this.pick = Math.max(0, list.length - 1);
      else if (k === "i" || k === "enter" || k === "right") { if (list[this.pick]) this.openPipeline(cx, list[this.pick].id); }
      else handled = false;
    } else if (this.mode === "log") {
      if (k === "n" || k === "down") this.go(this.cur + 1);
      else if (k === "e" || k === "up") this.go(this.cur - 1);
      else if (k === "ctrl-d") this.pageBy(1);
      else if (k === "ctrl-u") this.pageBy(-1);
      else if (k === "G") this.go(this.rows.length - 1);
      else if (k === "/") { this.searching = true; this.query = ""; }
      else if (k === "<" || k === ">") this.hoff = Math.max(0, this.hoff + (k === ">" ? 16 : -16));
      else if (k === "h" || k === "left") this.mode = "pipeline";
      else if (k === "r") this.retryJob(cx);
      else if (k === "p") this.play(cx);
      else if (k === "x") this.cancel(cx);
      else handled = false;
    } else {
      if (k === "n" || k === "down") this.jpick = Math.min(jobs.length - 1, this.jpick + 1);
      else if (k === "e" || k === "up") this.jpick = Math.max(0, this.jpick - 1);
      else if (k === "G") this.jpick = Math.max(0, jobs.length - 1);
      else if (k === "i" || k === "enter" || k === "right") this.openLog(cx, jobs[this.jpick]);
      else if (k === "h" || k === "left") this.side = "list";
      else if (k === "r") this.retryJob(cx);
      else if (k === "R") this.retryAll(cx);
      else if (k === "x") this.cancel(cx);
      else if (k === "p") this.play(cx);
      else handled = false;
    }
    if (handled || this.prefix) { cx.stop_propagation(); cx.notify(); }
  }

  pipelineRow(p, i, t) {
    const s = mark(t, p.status);
    const current = p.id === this.pid;
    const picked = this.side === "list" && i === this.pick;
    const where = p.mr != null ? this.ref(p.mr) : p.branch ?? p.ref;
    return v_flex().id(`p-${p.id}`).px(10).py(6).gap(2).rounded(7).cursor_pointer().flex_none()
      .when(current, (el) => el.bg(t.selected))
      .when(picked, (el) => el.border_1().border_color(t.accent))
      .hover((st) => st.bg(t.hover))
      .on_click((_e, cx) => { this.openPipeline(cx, p.id); this.handle.focus(); cx.notify(); })
      .child(h_flex().gap(6).items_center().min_w(0)
        .child(div().flex_none().text_color(s.color).child(s.text))
        .child(div().flex_none().text_size(11).text_color(t.dim).child(`#${p.number}`))
        .child(div().flex_1().min_w(0).truncate().text_size(12).child(p.title ?? "")))
      .child(h_flex().gap(8).items_center().text_size(11).text_color(t.dim).min_w(0)
        .child(div().min_w(0).truncate().text_color(p.mr != null ? t.accent : t.dim).child(where ?? ""))
        .when(Boolean(p.workflow), (el) => el.child(div().flex_none().child(p.workflow)))
        .child(div().flex_1())
        .when(Boolean(p.user), (el) => el.child(div().flex_none().truncate().max_w(110).text_color(p.mine ? t.foreground : t.dim).child(p.mine ? "you" : p.user)))
        .when(p.duration != null, (el) => el.child(div().flex_none().child(took(p.duration))))
        .child(div().flex_none().child(age(p.updated ?? p.created))));
  }

  listPane(t) {
    const list = this.list;
    let i = 0;
    const f = FILTERS[this.filter];
    const blocks = list ? GROUPS.map((g) => {
      const items = this.shown().filter((p) => g.test(p) && f.test(p, list));
      if (!items.length) return null;
      return v_flex().gap(2).flex_none()
        .child(div().px(10).pt(10).pb(4).text_size(11).text_color(t.muted).child(`${g.label} · ${items.length}`))
        .children(items.map((p) => this.pipelineRow(p, i++, t)));
    }).filter(Boolean) : [];
    const empty = this.listError ?? (!list ? (this.folder ? "Loading pipelines…" : "No folder for this tab.") : !i ? `No pipelines for "${f.label}".` : null);
    return v_flex().w(340).flex_none().h_full().min_h(0).border_r(1).border_color(t.border)
      .child(h_flex().h(36).flex_none().px(10).gap(6).items_center().border_b(1).border_color(t.border)
        .child(div().text_size(12).font_semibold().child(list?.forge === "github" ? "Workflow runs" : "Pipelines"))
        .child(div().text_size(11).text_color(t.dim).child(`· ${f.label}${this.history ? " · all runs" : ""}`))
        .child(div().flex_1())
        .when(this.listAt > 0, (el) => el.child(div().text_size(11).text_color(t.dim).child(age(new Date(this.listAt).toISOString())))))
      .child(div().flex_1().min_h(0).relative()
        .child(v_flex().id("ci-list").absolute().inset_0().overflow_y_scroll().px(6).pb(8).children(blocks)
          .when(Boolean(empty), (el) => el.child(div().p(12).text_size(12).text_color(this.listError ? t.blocked : t.dim).child(empty))))
        .child(Scrollbar.vertical("ci-list").absolute().inset_0()));
  }

  header(t) {
    const d = this.detail;
    if (!d) return null;
    const p = d.pipeline;
    const s = mark(t, p.status);
    const job = this.mode === "log" ? this.openJob() : null;
    const failed = this.jobs().filter((j) => j.status === "failed").length;
    const chip = (text, color) => div().flex_none().px(6).py(1).rounded(4).border_1().border_color(t.border).text_size(11).text_color(color ?? t.dim).child(text);
    return v_flex().flex_none().px(14).py(8).gap(4).border_b(1).border_color(t.border)
      .child(h_flex().gap(8).items_center().min_w(0)
        .child(div().flex_none().text_color(s.color).child(s.text))
        .child(div().flex_none().text_color(t.dim).child(`#${p.number}`))
        .child(div().flex_1().min_w(0).truncate().font_semibold().child(job ? job.name : p.title ?? "")))
      .child(h_flex().gap(6).items_center().min_w(0).text_size(11).text_color(t.dim)
        .child(div().min_w(0).truncate().child(`${p.mr != null ? `${this.ref(p.mr)} · ` : ""}${p.branch ?? p.ref} · ${String(p.sha ?? "").slice(0, 8)} · ${p.user ?? ""}${p.workflow ? ` · ${p.workflow}` : ""}`))
        .child(div().flex_1())
        .child(chip(p.status, s.color))
        .when(failed > 0, (el) => el.child(chip(`${failed} failed`, t.blocked)))
        .when(p.duration != null, (el) => el.child(chip(took(p.duration))))
        .when(Boolean(job), (el) => el.child(chip(`${job.status}${job.duration != null ? ` · ${took(job.duration)}` : ""}`, mark(t, job.status).color)))
        .when(this.mode === "log" && this.truncated, (el) => el.child(chip("log's end only", t.working))));
  }

  jobRow(j, i, t, stage) {
    const s = mark(t, j.status);
    const picked = this.side === "main" && i === this.jpick;
    const name = stage && j.name.startsWith(`${stage} / `) ? j.name.slice(stage.length + 3) : j.name;
    return h_flex().id(`j-${j.id}`).px(12).py(5).gap(8).items_center().rounded(6).cursor_pointer().flex_none().min_w(0)
      .when(picked, (el) => el.bg(t.selected).border_1().border_color(t.accent))
      .hover((st) => st.bg(t.hover))
      .on_click((_e, cx) => { this.jpick = i; this.side = "main"; this.openLog(cx, j); this.handle.focus(); cx.notify(); })
      .child(div().w(14).flex_none().text_color(s.color).child(s.text))
      .child(div().flex_1().min_w(0).truncate().text_size(12).text_color(j.status === "skipped" ? t.dim : t.foreground).child(name))
      .when(Boolean(j.failure) && j.status === "failed", (el) => el.child(div().flex_none().text_size(11).text_color(t.blocked).child(String(j.failure).replace(/_/g, " "))))
      .when(Boolean(j.allow_failure) && j.status === "failed", (el) => el.child(div().flex_none().text_size(11).text_color(t.dim).child("allowed to fail")))
      .when(j.retries > 0, (el) => el.child(div().flex_none().text_size(11).text_color(t.working).child(`×${j.retries + 1}`)))
      .when(Boolean(j.runner), (el) => el.child(div().flex_none().max_w(160).truncate().text_size(11).text_color(t.dim).child(j.runner)))
      .child(div().w(64).flex_none().text_right().text_size(11).text_color(t.dim).child(j.duration != null ? took(j.duration) : active(j.status) ? j.status : ""));
  }

  pipelinePane(t) {
    const d = this.detail;
    let i = 0;
    const blocks = (d?.stages ?? []).map((s) => {
      const bad = s.jobs.filter((j) => j.status === "failed").length;
      return v_flex().gap(1).flex_none()
        .child(h_flex().px(12).pt(12).pb(4).gap(6).text_size(11).text_color(t.muted)
          .child(div().child(s.name))
          .child(div().text_color(t.dim).child(`· ${s.jobs.length}`))
          .when(bad > 0, (el) => el.child(div().text_color(t.blocked).child(`· ${bad} failed`))))
        .children(s.jobs.map((j) => this.jobRow(j, i++, t, s.name)));
    });
    return div().flex_1().min_h(0).relative()
      .child(v_flex().id("ci-jobs").absolute().inset_0().overflow_y_scroll().px(6).pb(8).children(blocks))
      .child(Scrollbar.vertical("ci-jobs").absolute().inset_0());
  }

  logRow(r, i, t, size) {
    const at = i === this.cur;
    const hit = this.matches(r);
    const base = h_flex().id(`l-${i}`).w_full().h(rowHeight(size)).flex_none().items_center().border_l(2).border_color(at ? t.accent : "#00000000")
      .when(r.kind === "error" && !at, (el) => el.bg(t.ansi1 + "1c"))
      .when(r.kind === "group", (el) => el.bg(t.raised))
      .when(hit, (el) => el.bg(t.accent + "33"));
    const from = this.hoff;
    const parts = [];
    let pos = 0;
    for (const x of r.runs) {
      const a = Math.max(from, pos), b = pos + x.text.length;
      if (a < b) parts.push({ ...x, text: x.text.slice(a - pos) });
      pos = b;
    }
    return base
      .child(div().w(52).flex_none().pr(8).text_right().text_color(t.dim).child(String(i + 1)))
      .child(h_flex().flex_1().min_w(0).overflow_hidden().whitespace_nowrap()
        .when(r.kind === "group", (el) => el.font_semibold())
        .children(parts.length ? parts.map((x) => div().flex_none().whitespace_nowrap()
          .when(x.colour != null, (el) => el.text_color(t[`ansi${x.colour}`]))
          .when(x.bold, (el) => el.font_bold())
          .child(x.text)) : [div().child(" ")]));
  }

  logPane(t) {
    const size = settings().font_size;
    const message = this.logError ?? (!this.rows.length ? (this.loadingLog ? "Loading the log…" : "The log is empty.") : null);
    return div().id("ci-log-box").flex_1().min_h(0).relative().font_family(settings().font_family ?? "JetBrains Mono").text_size(size)
      .on_size_change((s, cx) => {
        const height = Math.floor(s.height / (settings().zoom || 1));
        if (height !== this.height) { this.height = height; cx.notify(); }
      })
      .when(Boolean(message), (el) => el.child(div().p(14).text_size(12).text_color(this.logError ? t.blocked : t.dim).child(message)))
      .when(this.rows.length > 0, (el) => el
        .child(v_virtual_list("ci-log", this.rows.length, rowHeight(size), (i) => String(i),
          (range) => this.rows.slice(range.start, range.end).map((r, k) => this.logRow(r, range.start + k, t, size))).track_scroll(this.scroll).w_full().h(this.height || 0)
          .on_item_click((key, cx) => { this.go(Number(key)); this.handle.focus(); cx.notify(); }))
        .child(Scrollbar.vertical("ci-log").viewport_from_layout().absolute().inset_0()));
  }

  mainPane(t) {
    const d = this.detail;
    const flash = this.busy ? { text: this.busy } : this.flash;
    const message = this.detailError ?? (!d ? (this.loadingDetail ? "Loading the pipeline…" : this.pid == null ? "Pick a pipeline." : "") : null);
    const errors = this.mode === "log" ? this.rows.filter((r) => r.kind === "error").length : 0;
    const hint = this.searching ? `/${this.query}▏  enter finds · esc stops`
      : this.prefix ? `${this.prefix}…  ${this.mode === "log" ? "e error · s match" : ""}${this.prefix === "g" ? "g top" : ""}`
      : this.side === "list" ? LIST_HINTS : this.mode === "log" ? `${errors} error lines · ${LOG_HINTS}` : PIPE_HINTS;
    return v_flex().flex_1().min_w(0).h_full().min_h(0)
      .child(this.header(t) ?? div())
      .when(Boolean(message), (el) => el.child(div().p(14).text_size(12).text_color(this.detailError ? t.blocked : t.dim).child(message)))
      .when(Boolean(d), (el) => el.child(this.mode === "log" ? this.logPane(t) : this.pipelinePane(t)))
      .child(h_flex().flex_none().h(26).px(12).gap(10).items_center().border_t(1).border_color(t.border).text_size(11)
        .child(div().flex_1().min_w(0).truncate().text_color(flash?.error ? t.blocked : flash ? t.foreground : t.dim)
          .child(this.searching || !flash ? hint : flash.text)));
  }

  render(cx) {
    const t = theme();
    return h_flex().id("ci").size_full().min_h(0).overflow_hidden().bg(t.background).text_color(t.foreground).text_size(13)
      .track_focus(this.handle)
      .on_key_down((e, cx) => this.key(e, cx))
      .on_mouse_down("left", (_e, cx) => { this.handle.focus(); if (Date.now() - this.listAt > STALE_MS) this.loadList(cx, true); })
      .child(this.listPane(t))
      .child(this.mainPane(t));
  }
}
