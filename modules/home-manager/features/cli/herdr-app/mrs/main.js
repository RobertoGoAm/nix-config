import { View, div } from "gpui-kit";
import { v_flex, h_flex, TextareaState, Textarea, Scrollbar, v_virtual_list, VirtualListScrollHandle } from "gpui-base";
import { run, exec, theme, settings, props, checking, nextCommand, window, terminals, shared, setShared, spaces, notify } from "herdr";

const POLL_MS = 120000;
const STALE_MS = 30000;
const CONFIRM_MS = 5000;

const rowHeight = (size) => Math.ceil(size * 1.7);
const charWidth = (size) => size * 0.62;

/** Tabs to spaces, to the next multiple of four, in one pass: a regex over a long line with no tab is quadratic. */
const untab = (text) => {
  if (!text.includes("\t")) return text;
  let out = "";
  let col = 0;
  let from = 0;
  for (let i = text.indexOf("\t"); i >= 0; i = text.indexOf("\t", from)) {
    col += i - from;
    const pad = 4 - (col % 4);
    out += text.slice(from, i) + " ".repeat(pad);
    col += pad;
    from = i + 1;
  }
  return out + text.slice(from);
};

/** A request whose head moved since the commit I last approved (as show recorded it). */
const movedSinceApproval = (m) => Boolean(m.approved_sha && m.head && m.approved_sha !== m.head);

const age = (when) => {
  const t = Date.parse(when ?? "");
  if (!Number.isFinite(t)) return "";
  const m = Math.floor((Date.now() - t) / 60000);
  if (m < 1) return "now";
  if (m < 60) return `${m}m`;
  if (m < 1440) return `${Math.floor(m / 60)}h`;
  if (m < 60 * 24 * 60) return `${Math.floor(m / 1440)}d`;
  return `${Math.floor(m / 43200)}mo`;
};

async function helper(args, timeout = 90000) {
  const r = await exec("mr-review", args, { timeout });
  let answer = null;
  try { answer = JSON.parse(r.stdout || "null"); } catch { answer = null; }
  if (r.code !== 0 || !answer || answer.error) {
    throw new Error(answer?.error || r.stderr.trim().split("\n").pop() || `mr-review ${args[0]} failed`);
  }
  return answer;
}

// One file's unified diff as rows. oc and nc are the old and new line counters
// at the row, which GitLab's line codes are made of even on a one-sided line.
function parseDiff(text) {
  const rows = [];
  let o = 0, n = 0;
  for (const line of text.split("\n")) {
    const m = line.startsWith("@@") ? /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@(.*)$/.exec(line) : null;
    if (m) {
      o = +m[1]; n = +m[2];
      rows.push({ kind: "hunk", text: line });
      continue;
    }
    const sign = line[0];
    const text = untab(line.slice(1)) || " ";
    if (sign === "+") { rows.push({ kind: "line", sign, old: null, new: n, oc: o, nc: n, text }); n++; }
    else if (sign === "-") { rows.push({ kind: "line", sign, old: o, new: null, oc: o, nc: n, text }); o++; }
    else if (sign === " ") { rows.push({ kind: "line", sign, old: o, new: n, oc: o, nc: n, text }); o++; n++; }
  }
  return rows;
}

// bat's colours, as runs of text in one of the terminal's sixteen colours,
// tabs widened as untab does.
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

// What a file's read mark holds: a push that changes the file's diff makes it
// another digest, and the file reads as unread again.
function digest(text) {
  let h = 5381;
  for (let i = 0; i < text.length; i++) h = ((h * 33) ^ text.charCodeAt(i)) >>> 0;
  return h.toString(36);
}

function wrap(text, cols) {
  const out = [];
  for (const para of String(text ?? "").replace(/\r/g, "").split("\n")) {
    let rest = untab(para);
    if (!rest) { out.push(""); continue; }
    while (rest.length > cols) {
      let cut = rest.lastIndexOf(" ", cols);
      if (cut < cols / 2) cut = cols;
      out.push(rest.slice(0, cut));
      rest = rest.slice(cut).replace(/^ /, "");
    }
    out.push(rest);
  }
  while (out.length > 1 && out[out.length - 1] === "") out.pop();
  return out;
}

const ENTITIES = { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'", nbsp: " ", "#39": "'" };
const unentity = (s) => s.replace(/&(amp|lt|gt|quot|apos|nbsp|#39);/g, (_, e) => ENTITIES[e]);

const INLINE = new RegExp([
  /\\([\\`*_{}[\]()#+\-.!|~<>])/.source,
  /(`+)(.+?)\2/.source,
  /!\[([^\]]*)\]\(([^)\s]*)[^)]*\)/.source,
  /\[([^\]]+)\]\(([^)\s]+)[^)]*\)/.source,
  /<(https?:\/\/[^>\s]+)>/.source,
  /(https?:\/\/[^\s<>()]*[^\s<>().,;:!?'"])/.source,
  /\*\*(.+?)\*\*|__(.+?)__/.source,
  /~~(.+?)~~/.source,
  /(?<![\w*])\*(?![\s*])(.+?)(?<![\s*])\*(?![\w*])|(?<![\w_])_(?![\s_])(.+?)(?<![\s_])_(?![\w_])/.source,
  /<\/?[a-zA-Z][^>]*>/.source,
].join("|"), "g");

function inline(text, style = {}) {
  const runs = [];
  const add = (s, extra = {}) => { if (s) runs.push({ text: unentity(s), ...style, ...extra }); };
  let last = 0;
  for (const m of text.matchAll(INLINE)) {
    add(text.slice(last, m.index));
    last = m.index + m[0].length;
    if (m[1] != null) add(m[1]);
    else if (m[3] != null) runs.push({ text: m[3], ...style, code: true });
    else if (m[5] != null) add(`▣ ${m[4] || "image"}`, { url: m[5] });
    else if (m[6] != null) runs.push(...inline(m[6], { ...style, url: m[7] }));
    else if (m[8] != null) add(m[8], { url: m[8] });
    else if (m[9] != null) add(m[9], { url: m[9] });
    else if (m[10] != null || m[11] != null) runs.push(...inline(m[10] ?? m[11], { ...style, bold: true }));
    else if (m[12] != null) runs.push(...inline(m[12], { ...style, strike: true }));
    else if (m[13] != null || m[14] != null) runs.push(...inline(m[13] ?? m[14], { ...style, italic: true }));
  }
  add(text.slice(last));
  return runs;
}

const runsText = (runs) => runs.map((x) => x.text).join("");

function sliceRuns(runs, from, to) {
  const out = [];
  let at = 0;
  for (const x of runs) {
    const a = Math.max(from, at), b = Math.min(to, at + x.text.length);
    if (a < b) out.push({ ...x, text: x.text.slice(a - at, b - at) });
    at += x.text.length;
  }
  return out;
}

function wrapRuns(runs, cols) {
  const text = runsText(runs);
  if (text.length <= cols) return [runs];
  const rows = [];
  let from = 0;
  while (text.length - from > cols) {
    let cut = text.lastIndexOf(" ", from + cols);
    if (cut <= from + cols / 2) cut = from + cols;
    rows.push(sliceRuns(runs, from, cut));
    from = cut;
    while (text[from] === " ") from++;
  }
  if (from < text.length) rows.push(sliceRuns(runs, from, text.length));
  return rows;
}

const tableCells = (line) => {
  const cells = [];
  let cell = "";
  const s = line.trim().replace(/^\|/, "").replace(/(?<!\\)\|$/, "");
  for (let i = 0; i < s.length; i++) {
    if (s[i] === "\\" && s[i + 1] === "|") { cell += "|"; i++; }
    else if (s[i] === "|") { cells.push(cell.trim()); cell = ""; }
    else cell += s[i];
  }
  cells.push(cell.trim());
  return cells;
};

/**
 * Markdown as rows of at most cols characters: { pre, runs, block }. pre is the
 * list marker or quote bar, and the indent of the rows a long item wraps onto.
 * Source lines stay lines, as GitHub draws them.
 */
function markdownRows(source, cols) {
  const rows = [];
  const lines = String(source ?? "").replace(/\r/g, "").replace(/<!--[\s\S]*?-->/g, "").replace(/<br\s*\/?>/gi, "\n").split("\n");
  const push = (runs, pre = "", block = null, hang = pre.length) => {
    const width = Math.max(10, cols - hang);
    wrapRuns(runs, width).forEach((part, k) => rows.push({ pre: k === 0 ? pre : " ".repeat(hang), runs: part, block }));
  };
  const blank = () => { if (rows.length && rows[rows.length - 1].runs.length) rows.push({ pre: "", runs: [], block: null }); };
  let fence = null;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const open = /^\s*(`{3,}|~{3,})/.exec(line);
    if (fence) {
      if (open && open[1][0] === fence[0] && open[1].length >= fence.length && !line.trim().slice(open[1].length).trim()) { fence = null; continue; }
      const text = untab(line);
      for (let from = 0; from < Math.max(1, text.length); from += cols - 2) rows.push({ pre: " ", runs: [{ text: text.slice(from, from + cols - 2) || " ", code: true }], block: "code" });
      continue;
    }
    if (open) { fence = open[1]; continue; }
    if (/^\s*\|.*\|\s*$/.test(line)) {
      const table = [];
      while (i < lines.length && /^\s*\|.*\|\s*$/.test(lines[i])) table.push(lines[i++]);
      i--;
      const rule = (l) => /^\s*\|?(\s*:?-+:?\s*\|)+\s*:?-*:?\s*\|?\s*$/.test(l);
      const cells = table.map((l) => (rule(l) ? null : tableCells(l).map((c) => inline(c))));
      const widths = [];
      for (const row of cells) row?.forEach((c, k) => { widths[k] = Math.max(widths[k] ?? 3, runsText(c).length); });
      cells.forEach((row, k) => {
        if (!row) { push([{ text: widths.map((w) => "─".repeat(w)).join("─┼─"), dim: true }]); return; }
        const runs = [];
        widths.forEach((w, c) => {
          if (c > 0) runs.push({ text: " │ ", dim: true });
          const cell = row[c] ?? [];
          runs.push(...cell.map((x) => (k === 0 && rule(table[1] ?? "") ? { ...x, bold: true } : x)));
          runs.push({ text: " ".repeat(w - runsText(cell).length) });
        });
        push(runs);
      });
      continue;
    }
    if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) { rows.push({ pre: "", runs: [{ text: "─".repeat(Math.min(cols, 72)), dim: true }], block: "rule" }); continue; }
    const heading = /^\s*(#{1,6})\s+(.*?)\s*#*\s*$/.exec(line);
    if (heading) {
      blank();
      push(inline(heading[2], { bold: true, heading: heading[1].length }), "", "heading");
      continue;
    }
    const quote = /^\s*((?:>\s?)+)(.*)$/.exec(line);
    if (quote) {
      const depth = (quote[1].match(/>/g) ?? []).length;
      push(inline(quote[2], { quote: true }), "│ ".repeat(depth));
      continue;
    }
    const item = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/.exec(line);
    if (item) {
      const indent = "  ".repeat(Math.min(6, Math.floor(untab(item[1]).length / 2)));
      const task = /^\[([ xX])\]\s+(.*)$/.exec(item[3]);
      const mark = task ? (task[1] === " " ? "☐ " : "☑ ") : /\d/.test(item[2]) ? `${item[2]} ` : "• ";
      push(inline(task ? task[2] : item[3], task && task[1] !== " " ? { dim: true } : {}), indent + mark);
      continue;
    }
    const lead = Math.min(12, untab(line).match(/^ */)[0].length);
    const runs = inline(line.trim());
    if (!runsText(runs).trim()) {
      if (!line.trim()) blank();
      continue;
    }
    push(runs, " ".repeat(lead));
  }
  while (rows.length && !rows[rows.length - 1].runs.length) rows.pop();
  while (rows.length && !rows[0].runs.length) rows.shift();
  return rows;
}

const pipelineMark = (t, status) => {
  const s = String(status ?? "none").toLowerCase();
  if (s === "success") return { text: "✓", color: t.done, label: "pipeline passed" };
  if (s === "failed") return { text: "✗", color: t.blocked, label: "pipeline failed" };
  if (/running|pending|created|preparing|waiting|scheduled/.test(s)) return { text: "●", color: t.working, label: `pipeline ${s}` };
  if (s === "manual") return { text: "▸", color: t.dim, label: "pipeline waits for a manual job" };
  if (s === "canceled" || s === "skipped") return { text: "–", color: t.dim, label: `pipeline ${s}` };
  return null;
};

// Reviewed: approved by me (GitLab), or given my approval or my changes
// asked for (GitHub, which drops a review request once it is answered).
const GROUPS = [
  { id: "review", label: "To review", test: (m) => m.review && !m.mine && !m.reviewed },
  { id: "reviewed", label: "Reviewed", test: (m) => !m.mine && m.reviewed },
  { id: "mine", label: "Mine", test: (m) => m.mine },
  { id: "others", label: "Others", test: (m) => !m.mine && !m.review && !m.reviewed },
];

const HINTS = "n e move · h i sideways · N E request · f files · b sidebar · ]f [f file · ]c [c change · ]t [t thread · gx link · m read · w wrap · v select · c comment · C general · r reply · x resolve · D drop draft · a approve · S submit · o browser · P pipeline · t tuicr · R refresh";
const LIST_HINTS = "n e move · enter or i open · f requests or files · m read · esc back · b hides the sidebar";

export default class Mrs extends View {
  init(_props, cx) {
    const p = props() ?? {};
    this.folder = p.folder ?? null;
    this.space = p.space ?? "";
    // The space's own repository's tab keeps its state under the space; a tab
    // for another repository in the space (the review hook opens one for a
    // request there) under a scope of its own.
    this.scope = p.scope ?? this.space;
    this.handle = cx.focus_handle();
    this.scroll = VirtualListScrollHandle.new();
    this.list = null;
    this.listError = null;
    this.listAt = 0;
    this.detail = null;
    this.detailError = null;
    this.detailAt = 0;
    this.loadingList = false;
    this.loadingDetail = false;
    this.token = 0;
    this.rows = [];
    this.cur = 0;
    this.visual = null;
    this.side = "diff";
    this.pick = 0;
    this.prefix = null;
    this.confirm = null;
    this.busy = null;
    this.flash = null;
    this.editing = null;
    this.cols = 100;
    this.width = 0;
    this.longest = 0;
    this.activeBefore = true;
    this.editor = TextareaState.new({ placeholder: "Comment (markdown)", rows: 3 });
    this.editor.set_auto_grow(3, 10);
    this.editor.on("submit", (_e, cx) => this.save(cx));
    this.approvedAt = {};
    if (checking()) return;
    let saved = null;
    try { saved = JSON.parse(localStorage.getItem(`sel:${this.scope}`) ?? "null"); } catch { saved = null; }
    this.iid = Number.isInteger(saved) ? saved : null;
    this.reads = {};
    this.wrap = this.stored("wrap", true);
    this.hoff = 0;
    // The sidebar: shown or not, and its requests or the request's files.
    this.bar = this.stored("bar", true);
    this.barView = this.stored("barView", "mrs");
    this.filePick = 0;
    this.known = this.stored(`known:${this.scope}`, null);
    this.approvedAt = this.stored(`approved:${this.scope}`, {});
    this.seen = this.stored(`seen:${this.scope}`, null);
    try { this.handled = Number(localStorage.getItem(`handled:${this.scope}`)) || 0; } catch { this.handled = 0; }
    this.loadList(cx);
    this.takeRequest(cx);
    cx.timer.every(POLL_MS, (cx) => this.poll(cx));
    cx.timer.every(3000, (cx) => {
      const active = window()?.active !== false;
      if (active && !this.activeBefore) this.freshen(cx);
      this.activeBefore = active;
      this.takeRequest(cx);
      this.saveAnchor();
    });
    cx.spawn(async (cx) => {
      for (;;) {
        const c = await nextCommand();
        if (c === "focus") {
          this.takeRequest(cx);
          if (this.editing) this.editor.focus();
          else this.handle.focus();
          this.freshen(cx);
        }
        cx.notify();
      }
    });
  }

  poll(cx) {
    this.loadList(cx, true);
  }

  stored(key, fallback) {
    try { return JSON.parse(localStorage.getItem(key) ?? "null") ?? fallback; } catch { return fallback; }
  }

  store(key, value) {
    try { localStorage.setItem(key, JSON.stringify(value)); } catch {}
  }

  // Requests that came in since the last look, or that now ask for my review,
  // are announced once; the first list of a tab only learns what is there.
  announce(list) {
    const before = this.known;
    this.known = Object.fromEntries(list.mrs.map((m) => [m.iid, Boolean(m.review)]));
    this.store(`known:${this.scope}`, this.known);
    if (this.seen == null) {
      this.seen = list.mrs.map((m) => m.iid);
      this.store(`seen:${this.scope}`, this.seen);
    }
    if (!before || checking()) return;
    const fresh = list.mrs.filter((m) => !m.mine && (!(m.iid in before) || (m.review && !before[m.iid])));
    if (!fresh.length) return;
    const project = String(list.project ?? "").split("/").pop();
    const one = fresh.length === 1 ? fresh[0] : null;
    const tab = this.ownTab();
    notify({
      title: one ? `${project}: ${this.ref(one.iid)} ${one.review ? "waits for your review" : "is new"}` : `${fresh.length} new requests in ${project}`,
      body: one ? `${one.title} · ${one.author}` : fresh.map((m) => `${this.ref(m.iid)} ${m.title}`).join("\n"),
      level: "info",
      action: tab ? { name: "tab.select", args: { id: tab.id } } : undefined,
    });
  }

  // This tab, by the name it was opened with: "MRs · <repository>", or for
  // the space's own repository the first MRs tab, whatever it is called.
  ownTab() {
    const tabs = spaces().find((x) => x.id === this.space)?.tabs ?? [];
    const name = `MRs · ${String(this.folder ?? "").split("/").filter(Boolean).pop()}`;
    return tabs.find((x) => x.name === name) ?? (this.scope === this.space ? tabs.find((x) => x.name.startsWith("MRs · ")) : null);
  }

  // Whether a request names this tab: one for another repository names its
  // checkout (review.folder, or folder in shared("mrs.open")), one for the
  // space's own names none.
  mine(folder) {
    return this.scope === this.space ? !folder : folder === this.folder;
  }

  unseen(m) { return !m.mine && Array.isArray(this.seen) && !this.seen.includes(m.iid); }

  freshen(cx) {
    if (Date.now() - this.listAt > STALE_MS) this.loadList(cx, true);
  }

  loadList(cx, quiet = false) {
    if (!this.folder || this.fetching) return;
    this.fetching = true;
    this.loadingList = !quiet || !this.list;
    cx.spawn(async (cx) => {
      try {
        const list = await helper(["list", this.folder]);
        this.list = list;
        if (Array.isArray(list.mrs)) this.announce(list);
        this.listError = null;
        this.listAt = Date.now();
        const mrs = this.ordered();
        const shown = mrs.find((m) => m.iid === this.iid);
        const present = new Set(list.mrs?.map((m) => m.iid) ?? []);
        for (const iid of Object.keys(this.approvedAt)) if (!present.has(Number(iid))) delete this.approvedAt[iid];
        this.store(`approved:${this.scope}`, this.approvedAt);
        if (!shown && !this.editing) {
          const first = this.iid == null ? this.nextUp(mrs) ?? mrs[0] : null;
          if (first) { this.iid = first.iid; this.loadDetail(cx); }
          else if (this.iid != null) this.loadDetail(cx, true);
        } else if (shown && (!this.detail || this.detail.mr.iid !== shown.iid || this.changedSince(shown))) {
          if (!this.editing) this.loadDetail(cx, Boolean(this.detail));
        }
        this.pick = Math.max(0, mrs.findIndex((m) => m.iid === this.iid));
      } catch (e) {
        this.listError = String(e.message ?? e);
      } finally {
        this.fetching = false;
        this.loadingList = false;
        cx.notify();
      }
    });
    cx.notify();
  }

  // A request to show, asked for after the last one taken: by the review
  // hook, through the labels of an agent in this space that just opened it
  // (review.at in seconds), or by the agents mod's pill, Cmd+Shift+R and the
  // requests list, through shared("mrs.open") (at in milliseconds).
  requested() {
    let best = null;
    const s = shared("mrs.open");
    if (s && s.space === this.space && this.mine(s.folder) && Number.isInteger(s.iid) && s.at > this.handled) best = { iid: s.iid, at: s.at };
    for (const t of terminals()) {
      const l = t.labels;
      if (l?.["review.view"] !== "mrs") continue;
      const machine = t.address.includes("/") ? t.address.split("/")[0] + "/" : "";
      if (machine + l["herdr.space"] !== this.space || !this.mine(l["review.folder"] || null)) continue;
      const iid = Number(l["review.url"]?.match(/\/(?:-\/merge_requests|pull)\/(\d+)/)?.[1]);
      const at = Number(l["review.at"]) * 1000;
      if (iid && at > this.handled && at > (best?.at ?? 0)) best = { iid, at };
    }
    return best;
  }

  takeRequest(cx) {
    const r = !this.editing && this.requested();
    if (!r) return;
    this.handled = r.at;
    try { localStorage.setItem(`handled:${this.scope}`, String(r.at)); } catch {}
    this.side = "diff";
    this.open(cx, r.iid);
    this.loadList(cx, true);
    cx.notify();
  }

  changedSince(m) {
    if (!this.detail) return true;
    if (Date.now() - this.detailAt > POLL_MS) return true;
    const d = this.detail.mr;
    return Date.parse(m.updated) > this.detailAt || d.approved !== m.approved || (m.pipeline ?? "none") !== String(d.pipeline ?? "none").toLowerCase();
  }

  loadDetail(cx, quiet = false) {
    if (this.iid == null) return;
    const token = ++this.token;
    const iid = this.iid;
    if (!quiet || this.detail?.mr.iid !== iid) this.loadingDetail = true;
    cx.spawn(async (cx) => {
      try {
        const detail = await helper(["show", this.folder, String(iid)]);
        if (token !== this.token) return;
        if (!/^open/.test(String(detail.mr?.state ?? "open")) && this.list && !this.list.mrs?.some((m) => m.iid === iid)) {
          this.moveOn(cx, iid);
          return;
        }
        const same = this.detail?.mr.iid === iid;
        const keep = same ? this.anchor() : detail.state?.pos ?? this.savedAnchor(iid);
        this.detail = detail;
        this.detailError = null;
        this.detailAt = Date.now();
        this.reads = detail.state?.reads ?? this.stored(`read:${this.scope}:${iid}`, {});
        this.savedText = JSON.stringify(detail.state?.pos ?? null);
        this.build();
        this.restore(keep, same ? "keep" : "center");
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

  /** Reviewed puts the ones approved here first, the latest on top. */
  groupItems(g) {
    const items = (this.list?.mrs ?? []).filter(g.test);
    if (g.id === "review") {
      const again = (m) => (movedSinceApproval(m) && !m.approved_by_me ? 0 : 1);
      return items.map((m, k) => ({ m, k })).sort((a, b) => again(a.m) - again(b.m) || a.k - b.k).map((x) => x.m);
    }
    if (g.id !== "reviewed") return items;
    const at = (m) => this.approvedAt[m.iid] ?? 0;
    return items.map((m, k) => ({ m, k })).sort((a, b) => at(b.m) - at(a.m) || a.k - b.k).map((x) => x.m);
  }

  ordered() {
    return GROUPS.flatMap((g) => this.groupItems(g));
  }

  nextUp(mrs) {
    return mrs.find(GROUPS[0].test) ?? mrs.find(GROUPS[1].test) ?? null;
  }

  moveOn(cx, gone) {
    const next = this.nextUp(this.ordered());
    this.say(`${this.ref(gone)} is no longer open.`);
    if (next) {
      this.pick = this.ordered().indexOf(next);
      this.open(cx, next.iid);
      return;
    }
    this.token++;
    this.iid = null;
    this.detail = null;
    this.detailError = null;
    this.loadingDetail = false;
    this.rows = [];
    this.cur = 0;
    this.visual = null;
    this.confirm = null;
    try { localStorage.setItem(`sel:${this.scope}`, "null"); } catch {}
  }

  filesShown() { return this.barView === "files" && Boolean(this.detail); }

  open(cx, iid) {
    if (iid === this.iid && this.detail?.mr.iid === iid) { this.side = "diff"; return; }
    this.saveAnchor();
    this.iid = iid;
    this.visual = null;
    this.confirm = null;
    this.detail = this.detail?.mr.iid === iid ? this.detail : null;
    this.rows = [];
    this.cur = 0;
    try { localStorage.setItem(`sel:${this.scope}`, JSON.stringify(iid)); } catch {}
    if (Array.isArray(this.seen) && !this.seen.includes(iid)) {
      this.seen = [...this.seen.filter((x) => this.list?.mrs?.some((m) => m.iid === x)), iid];
      this.store(`seen:${this.scope}`, this.seen);
    }
    this.loadDetail(cx);
  }

  build() {
    const d = this.detail;
    const rows = [];
    const cols = Math.max(40, this.cols);
    const push = (row) => rows.push(row);
    const threads = d.threads ?? [];
    const drafts = d.drafts ?? [];
    const placed = new Set();
    const placedDrafts = new Set();
    const onLine = (at, file, row) => at && (at.path === file.new_path || at.old_path === file.old_path)
      && (at.new_line != null ? row.new === at.new_line : at.old_line != null && row.old === at.old_line && row.new == null);
    const thread = (th, fi) => {
      placed.add(th.id);
      th.notes.forEach((note, k) => {
        const status = k === 0 && th.resolvable ? (th.resolved ? "resolved" : "open") : "";
        push({ kind: "note", head: true, file: fi, thread: th.id, author: note.author, when: note.created, status, reply: k > 0 });
        for (const text of wrap(note.body, cols - (k > 0 ? 4 : 2))) push({ kind: "note", file: fi, thread: th.id, text, reply: k > 0, resolved: th.resolved });
      });
      for (const dr of drafts.filter((x) => x.reply_to === th.id)) draft(dr, fi, true);
    };
    const draft = (dr, fi, reply = false) => {
      placedDrafts.add(dr.id);
      push({ kind: "draft", head: true, file: fi, draft: dr.id, reply });
      for (const text of wrap(dr.body, cols - 4)) push({ kind: "draft", file: fi, draft: dr.id, text, reply });
    };

    const description = markdownRows(d.mr.description, cols - 2);
    if (description.length) {
      push({ kind: "title", text: "Description" });
      for (const md of description) push({ kind: "md", ...md });
      push({ kind: "gap" });
    }
    // What changed since my approval, when the head moved since: the commit I
    // approved and when, whether a push reset it, the commits since and the
    // request's files they changed, each one a jump to its diff (Enter).
    const sa = d.since_approval;
    const sinceFiles = new Set((sa?.files ?? []).map((f) => f.path));
    if (sa && !sa.same) {
      push({ kind: "title", text: sa.reset ? "Since your approval · a push reset it: a approves again" : "Since your approval · it still stands" });
      push({ kind: "text", text: `You approved ${sa.sha.slice(0, 8)}${sa.at ? `, ${age(sa.at)} ago` : ""}.${sa.rebased ? " The branch was rebased since: these are the commits made after your approval, and the files' changes against it." : ""}` });
      if (sa.unknown) push({ kind: "text", text: "That commit can't be fetched any more: o opens the request in the browser to compare." });
      const commits = sa.commits ?? [];
      for (const c of commits.slice(0, 15)) push({ kind: "text", text: `${c.sha}  ${c.title}` });
      if (commits.length > 15) push({ kind: "text", text: `… and ${commits.length - 15} more commits` });
      for (const f of sa.files ?? []) {
        const fi = d.files.findIndex((x) => (x.new_path ?? x.old_path) === f.path);
        push({ kind: "since", file: fi >= 0 ? fi : null, path: f.path, add: f.add, del: f.del });
      }
      if (!(sa.files ?? []).length && !sa.unknown) push({ kind: "text", text: "None of the request's files changed: the push only touched history (a rebase or merge of the target)." });
      push({ kind: "gap" });
    }
    let longest = 0;
    const width = Math.max(20, cols - 4);
    this.stats = [];
    d.files.forEach((f, fi) => {
      const parsed = f.too_large ? [] : parseDiff(f.diff ?? "");
      const add = f.too_large && f.add != null ? f.add : parsed.filter((r) => r.sign === "+").length;
      const del = f.too_large && f.del != null ? f.del : parsed.filter((r) => r.sign === "-").length;
      this.stats[fi] = { add, del };
      const read = this.reads[f.new_path] === digest(f.diff ?? "");
      push({ kind: "file", file: fi, status: f.status, path: f.new_path, from: f.status === "R" ? f.old_path : null, add, del, read, since: sinceFiles.has(f.new_path) && !(sa?.same) });
      if (read) {
        const here = (at) => at && (at.path === f.new_path || at.old_path === f.old_path);
        for (const th of threads) if (here(th.at)) placed.add(th.id);
        for (const dr of drafts) if (here(dr.at)) placedDrafts.add(dr.id);
        return;
      }
      if (f.too_large) push({ kind: "text", file: fi, text: "Too large to show here: open it in the browser (o) or tuicr (t)." });
      else if (f.generated) push({ kind: "text", file: fi, text: "Generated file." });
      else if (!(f.diff ?? "").trim()) push({ kind: "text", file: fi, text: f.status === "R" ? "Renamed; its content is unchanged." : "No change to its content: a mode change, or an empty or binary file." });
      let oi = 0, ni = 0;
      for (const r of parsed) {
        const row = { ...r, file: fi };
        if (r.kind === "line") {
          row.hl = r.sign === "-" ? f.hl_old?.[oi] : f.hl_new?.[ni];
          if (r.sign !== "+") oi++;
          if (r.sign !== "-") ni++;
        }
        longest = Math.max(longest, row.text.length);
        if (row.kind === "line" && this.wrap && row.text.length > width) {
          // A long line goes on over rows of its own, without numbers: each
          // keeps the line's numbers and counters, so it comments as the line.
          for (let from = 0; from < row.text.length;) {
            let to = Math.min(row.text.length, from + width);
            const space = to < row.text.length ? row.text.lastIndexOf(" ", to) : -1;
            if (space > from + width / 2) to = space + 1;
            push({ ...row, from, to, cont: from > 0 });
            from = to;
          }
        } else push(row);
        if (row.kind !== "line") continue;
        for (const th of threads) if (!placed.has(th.id) && onLine(th.at, f, row)) thread(th, fi);
        for (const dr of drafts) if (!dr.reply_to && !placedDrafts.has(dr.id) && onLine(dr.at, f, row)) draft(dr, fi);
      }
      const stray = threads.filter((th) => !placed.has(th.id) && th.at && (th.at.path === f.new_path || th.at.old_path === f.old_path));
      const strayDrafts = drafts.filter((dr) => !dr.reply_to && !placedDrafts.has(dr.id) && dr.at && (dr.at.path === f.new_path || dr.at.old_path === f.old_path));
      if (stray.length || strayDrafts.length) {
        push({ kind: "hunk", file: fi, text: "On lines no longer in the diff" });
        for (const th of stray) thread(th, fi);
        for (const dr of strayDrafts) draft(dr, fi);
      }
      push({ kind: "gap", file: fi });
    });
    const general = threads.filter((th) => !placed.has(th.id));
    const generalDrafts = drafts.filter((dr) => !placedDrafts.has(dr.id) && !dr.reply_to);
    if (general.length || generalDrafts.length) {
      push({ kind: "title", text: "Conversation" });
      for (const th of general) thread(th, null);
      for (const dr of generalDrafts) draft(dr, null);
    }
    for (const dr of drafts) if (!placedDrafts.has(dr.id)) draft(dr, null, true);
    this.rows = rows;
    this.longest = longest;
    this.cur = Math.min(this.cur, Math.max(0, rows.length - 1));
  }

  row(i = this.cur) { return this.rows[i] ?? null; }

  anchor(i = this.cur) {
    const r = this.row(i);
    if (!r) return null;
    const f = r.file != null ? this.detail?.files[r.file] : null;
    return { kind: r.kind, path: f?.new_path ?? null, old: r.old ?? null, new: r.new ?? null, thread: r.thread ?? null, draft: r.draft ?? null, index: i };
  }

  savedAnchor(iid) {
    try { return JSON.parse(localStorage.getItem(`pos:${this.scope}:${iid}`) ?? "null"); } catch { return null; }
  }

  saveAnchor() {
    if (!this.detail) return;
    const text = JSON.stringify(this.anchor());
    if (text === this.savedText) return;
    this.savedText = text;
    // Kept by mr-review, so the phone's page continues from here too.
    helper(["pos", this.folder, String(this.detail.mr.iid), text]).catch(() => {});
  }

  toggleWrap() {
    const a = this.anchor();
    this.wrap = !this.wrap;
    this.hoff = 0;
    this.store("wrap", this.wrap);
    if (this.detail) { this.build(); this.restore(a); }
    this.say(this.wrap ? "Long lines wrap." : "Long lines run on: h and i move them sideways.");
  }

  isRead(f) { return this.reads[f.new_path] === digest(f.diff ?? ""); }

  // The request's files in the sidebar: the ones still to review, then the
  // ones read, each in the diff's order.
  fileGroups() {
    const files = (this.detail?.files ?? []).map((f, fi) => ({ f, fi, read: this.isRead(f) }));
    return [
      { id: "todo", label: "To review", items: files.filter((x) => !x.read) },
      { id: "read", label: "Reviewed", items: files.filter((x) => x.read) },
    ];
  }

  orderedFiles() { return this.fileGroups().flatMap((g) => g.items); }

  // Shows a file in the diff: its header, with the cursor on it.
  showFile(fi) {
    const i = this.rows.findIndex((y) => y.kind === "file" && y.file === fi);
    if (i >= 0) { this.go(i); this.setTop(i); }
  }

  showBar(view) {
    if (view === "files" && !this.detail) { this.say("Open a request to see its files."); return; }
    this.bar = true;
    this.store("bar", true);
    if (view && view !== this.barView) { this.barView = view; this.store("barView", view); }
    if (this.barView === "files") {
      const here = this.row()?.file;
      const at = this.orderedFiles().findIndex((x) => x.fi === here);
      if (at >= 0) this.filePick = at;
    }
    this.side = "list";
  }

  toggleBar() {
    this.bar = !this.bar;
    this.store("bar", this.bar);
    if (!this.bar) this.side = "diff";
  }

  // Sideways, when lines run on rather than wrap; h past the left edge goes
  // to the sidebar, as h leaves a window in nvim.
  sideways(dir) {
    if (this.wrap) {
      if (dir < 0) this.showBar();
      else this.say("Lines wrap: w turns that off to move them sideways.");
      return;
    }
    if (dir < 0 && this.hoff === 0) { this.showBar(); return; }
    this.hoff = Math.max(0, Math.min(Math.max(0, this.longest - 20), this.hoff + dir * 16));
  }

  readCount() {
    return (this.detail?.files ?? []).filter((f) => this.isRead(f)).length;
  }

  /** How much of the request is read, by changed lines, a file without any counting as one. */
  readPercent() {
    const files = this.detail?.files ?? [];
    let all = 0, read = 0;
    files.forEach((f, fi) => {
      const s = this.stats?.[fi] ?? { add: 0, del: 0 };
      const w = Math.max(1, s.add + s.del);
      all += w;
      if (this.isRead(f)) read += w;
    });
    return all ? Math.round((100 * read) / all) : 0;
  }

  /** The file at the top of the diff as it is scrolled, or under the cursor before a layout. */
  fileBar(t) {
    const d = this.detail;
    if (!d || !this.rows.length) return null;
    const v = this.view();
    const top = this.rows[v ? Math.min(v.first, this.rows.length - 1) : this.cur];
    const fi = top?.file;
    if (fi == null || top.kind === "file") return null;
    const f = d.files[fi];
    const s = this.stats?.[fi] ?? { add: 0, del: 0 };
    const color = f.status === "A" ? t.ansi2 : f.status === "D" ? t.ansi1 : t.working;
    return h_flex().flex_none().h(24).px(14).gap(8).items_center().border_b(1).border_color(t.border).bg(t.raised).text_size(11)
      .child(div().flex_none().text_color(color).child(f.status))
      .child(div().flex_1().min_w(0).truncate().font_semibold().child(f.status === "R" ? `${f.old_path} → ${f.new_path}` : f.new_path))
      .when(this.isRead(f), (el) => el.child(div().flex_none().text_color(t.done).child("✓ read")))
      .child(div().flex_none().text_color(t.ansi2).child(`+${s.add}`))
      .child(div().flex_none().text_color(t.ansi1).child(`−${s.del}`))
      .child(div().flex_none().text_color(t.dim).child(`file ${fi + 1} of ${d.files.length}`));
  }

  // Marks the cursor's file read (or the one picked in the sidebar's files),
  // folding it away and moving on to the next unread one, or unfolds it
  // again; saved at once, with the place.
  markRead(fi = this.row()?.file) {
    const d = this.detail;
    const r = fi == null ? null : { file: fi };
    if (!d || r?.file == null) { this.say("Put the cursor in a file to mark it read."); return; }
    const f = d.files[r.file];
    const was = this.isRead(f);
    if (was) delete this.reads[f.new_path];
    else this.reads[f.new_path] = digest(f.diff ?? "");
    helper(["read", this.folder, String(d.mr.iid), f.new_path, was ? "" : this.reads[f.new_path]])
      .catch((e) => this.say(`Could not keep the mark: ${e.message ?? e}`, true));
    this.visual = null;
    this.build();
    const header = (x) => this.rows.findIndex((y) => y.kind === "file" && y.file === x);
    const unread = (y) => y.kind === "file" && !y.read;
    // The next file to review: after this one, or else the first one left.
    let next = this.rows.findIndex((y) => unread(y) && y.file > r.file);
    if (next < 0) next = this.rows.findIndex(unread);
    if (was || next < 0) {
      this.cur = header(r.file);
      this.reveal(this.cur, "jump");
    } else {
      // On its first change, with the file's header at the top of the diff
      // when both fit; else the change in the middle.
      let change = next + 1;
      while (change < this.rows.length && this.rows[change].file === this.rows[next].file && !this.isChange(this.rows[change], change)) change++;
      if (change >= this.rows.length || this.rows[change].file !== this.rows[next].file) change = next;
      this.cur = change;
      const shown = Math.floor((this.height || 600) / rowHeight(settings().font_size));
      if (change - next < shown - 3) this.setTop(next);
      else this.scroll.scroll_to_item(change, "center");
    }
    this.saveAnchor();
    const n = this.readCount();
    this.say(was ? `${f.new_path} is unread again.` : n === d.files.length ? `All ${n} files read.` : `Read ${n} of ${d.files.length} files.`);
  }

  restore(a, how = "center") {
    if (!a) { this.cur = 0; this.scroll.scroll_to_item(0, "top"); return; }
    const files = this.detail.files;
    let i = -1;
    if (a.thread) i = this.rows.findIndex((r) => r.thread === a.thread && r.head);
    if (i < 0 && a.draft) i = this.rows.findIndex((r) => r.draft === a.draft && r.head);
    if (i < 0 && a.path) {
      i = this.rows.findIndex((r) => r.kind === "line" && files[r.file]?.new_path === a.path && r.old === a.old && r.new === a.new);
      if (i < 0) i = this.rows.findIndex((r) => r.kind === "file" && r.path === a.path);
    }
    this.cur = i >= 0 ? i : Math.min(a.index ?? 0, this.rows.length - 1);
    this.cur = Math.max(0, this.cur);
    if (how === "keep") this.reveal(this.cur);
    else this.scroll.scroll_to_item(this.cur, "center");
  }

  go(i, how) {
    if (!this.rows.length) return;
    this.cur = Math.max(0, Math.min(this.rows.length - 1, i));
    this.reveal(this.cur, how);
    this.saveAnchor();
  }

  /** The rows on screen, from the list's last layout; null before it has one. */
  view() {
    const rh = rowHeight(settings().font_size);
    const h = this.scroll.viewport_size().height;
    if (!h) return null;
    const first = Math.ceil(Math.abs(this.scroll.offset().y) / rh);
    const count = Math.max(1, Math.floor(h / rh));
    return { first, last: first + count - 1, count };
  }

  /**
   * Scrolls only when row i would be off screen or within the margin of an
   * edge, as nvim's scrolloff does; how "jump" centres a row that is off screen.
   */
  reveal(i, how) {
    const v = this.view();
    if (!v) { this.scroll.scroll_to_item(i, "center"); return; }
    const margin = Math.min(3, Math.floor((v.count - 1) / 2));
    if (i >= v.first + margin && i <= v.last - margin) return;
    if (how === "jump" && (i < v.first || i > v.last)) { this.scroll.scroll_to_item(i, "center"); return; }
    this.setTop(i < v.first + margin ? i - margin : i - v.count + 1 + margin, v);
  }

  /**
   * Makes row top the first on screen. scroll_to_item brings a row to its
   * nearest edge and leaves a visible one alone, so going down it asks for
   * the row that will be last.
   */
  setTop(top, v = this.view()) {
    top = Math.max(0, Math.min(top, this.rows.length - 1));
    if (!v || top < v.first) this.scroll.scroll_to_item(top, "top");
    else if (top > v.first) this.scroll.scroll_to_item(Math.min(this.rows.length - 1, top + v.count - 1), "top");
  }

  /** Ctrl-d and Ctrl-u: the view and the cursor move together. */
  pageBy(dir) {
    const v = this.view();
    const n = this.page();
    if (v) this.setTop(Math.min(this.rows.length - v.count, v.first + dir * n), v);
    this.cur = Math.max(0, Math.min(this.rows.length - 1, this.cur + dir * n));
    if (!v) this.reveal(this.cur);
    this.saveAnchor();
  }

  seek(dir, test) {
    for (let i = this.cur + dir; i >= 0 && i < this.rows.length; i += dir) {
      if (test(this.rows[i], i)) { this.go(i, "jump"); return true; }
    }
    return false;
  }

  isChange(r, i) {
    if (r.kind !== "line" || r.sign === " ") return false;
    const before = this.rows[i - 1];
    return !(before?.kind === "line" && before.sign !== " ");
  }

  page() { return Math.max(4, Math.floor((this.height || 600) / rowHeight(settings().font_size) / 2)); }

  say(text, error = false) { this.flash = { text, error, at: Date.now() }; }

  act(cx, label, args, done, after) {
    if (this.busy) return;
    this.busy = label;
    cx.spawn(async (cx) => {
      try {
        await helper(args);
        after?.();
        if (done) this.say(done);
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

  threadHere() {
    const r = this.row();
    if (!r) return null;
    if (r.thread) return this.detail.threads.find((t) => t.id === r.thread) ?? null;
    if (r.kind === "line") {
      for (let i = this.cur + 1; i < this.rows.length && (this.rows[i].kind === "note" || this.rows[i].kind === "draft"); i++) {
        if (this.rows[i].thread) return this.detail.threads.find((t) => t.id === this.rows[i].thread) ?? null;
      }
    }
    return null;
  }

  lineArgs(r) {
    const f = this.detail.files[r.file];
    return [f.new_path, f.old_path, r.sign === "+" ? "" : String(r.old), r.sign === "-" ? "" : String(r.new)];
  }

  startComment(cx, general = false) {
    if (!this.detail) return;
    if (general) {
      this.editing = { kind: "general", label: "General comment" };
    } else {
      let from = this.visual != null ? Math.min(this.visual, this.cur) : this.cur;
      let to = this.visual != null ? Math.max(this.visual, this.cur) : this.cur;
      const lines = this.rows.slice(from, to + 1).map((r, k) => ({ r, i: from + k })).filter((x) => x.r.kind === "line");
      if (!lines.length) { this.say("Move onto a line of code to comment on it, or press C for a general comment."); return; }
      if (new Set(lines.map((x) => x.r.file)).size > 1) { this.say("A selection can't span files.", true); return; }
      const first = lines[0].r, last = lines[lines.length - 1].r;
      const f = this.detail.files[last.file];
      const at = (r) => (r.sign === "-" ? `−${r.old}` : `${r.new}`);
      const range = lines.length > 1
        ? { start: { oc: first.oc, nc: first.nc, type: first.sign === "+" ? "new" : "old", old: first.sign === "+" ? null : first.old, new: first.sign === "-" ? null : first.new },
            end: { oc: last.oc, nc: last.nc, type: last.sign === "+" ? "new" : "old", old: last.sign === "+" ? null : last.old, new: last.sign === "-" ? null : last.new } }
        : null;
      this.editing = { kind: "line", args: this.lineArgs(last), range, label: `Comment on ${f.new_path.split("/").pop()}:${lines.length > 1 ? `${at(first)}–${at(last)}` : at(last)}` };
    }
    this.editor.set_value("");
    this.editor.focus();
    cx.notify();
  }

  startReply(cx) {
    const th = this.threadHere();
    if (!th) { this.say("Move onto a thread to reply to it."); return; }
    this.editing = { kind: "reply", thread: th.id, label: `Reply to ${th.notes[0]?.author ?? "thread"}` };
    this.editor.set_value("");
    this.editor.focus();
    cx.notify();
  }

  cancel(cx) {
    this.editing = null;
    this.handle.focus();
    cx.notify();
  }

  save(cx) {
    const e = this.editing;
    const body = this.editor.value().trim();
    if (!e) return;
    if (!body) { this.cancel(cx); return; }
    const iid = String(this.detail.mr.iid);
    const args = e.kind === "reply" ? ["reply", this.folder, iid, e.thread, body]
      : e.kind === "general" ? ["comment", this.folder, iid, body]
      : ["comment", this.folder, iid, body, ...e.args, ...(e.range ? [JSON.stringify(e.range)] : [])];
    this.editing = null;
    this.visual = null;
    this.handle.focus();
    this.act(cx, "Saving draft…", args, "Draft saved. S publishes your drafts.");
  }

  resolve(cx) {
    const th = this.threadHere();
    if (!th) { this.say("Move onto a thread to resolve it."); return; }
    if (!th.resolvable) { this.say("That thread can't be resolved.", true); return; }
    this.act(cx, th.resolved ? "Reopening…" : "Resolving…", ["resolve", this.folder, String(this.detail.mr.iid), th.id, th.resolved ? "false" : "true"], th.resolved ? "Thread reopened." : "Thread resolved.");
  }

  dropDraft(cx) {
    const r = this.row();
    if (!r?.draft) { this.say("Move onto one of your drafts to drop it."); return; }
    this.act(cx, "Dropping draft…", ["undraft", this.folder, String(this.detail.mr.iid), String(r.draft)], "Draft dropped.");
  }

  approve(cx) {
    const mr = this.detail?.mr;
    if (!mr) return;
    if (mr.approved_by_me) {
      this.act(cx, "Revoking…", ["unapprove", this.folder, String(mr.iid)], "Approval revoked.", () => this.approvedHere(mr.iid, false));
      return;
    }
    if (!mr.can_approve) { this.say(mr.author === this.detail.me ? "You can't approve your own request." : "You can't approve this one.", true); return; }
    const n = this.detail.drafts?.length ?? 0;
    if (this.github() && n) {
      // GitHub keeps one review in the making: approving submits the drafts too.
      if (this.confirm?.what !== "approve" || Date.now() - this.confirm.at > CONFIRM_MS) {
        this.confirm = { what: "approve", at: Date.now() };
        this.say(`Press a again to approve. GitHub publishes your ${n} draft${n === 1 ? "" : "s"} with the approval.`);
        return;
      }
      this.confirm = null;
    }
    this.act(cx, "Approving…", ["approve", this.folder, String(mr.iid)], "Approved.", () => this.approvedHere(mr.iid, true));
  }

  /** Moves the request into Reviewed at once, without waiting for the list. */
  approvedHere(iid, approved) {
    if (approved) this.approvedAt[iid] = Date.now();
    else delete this.approvedAt[iid];
    this.store(`approved:${this.scope}`, this.approvedAt);
    const m = this.list?.mrs?.find((x) => x.iid === iid);
    if (m) m.reviewed = approved;
    this.pick = Math.max(0, this.ordered().findIndex((x) => x.iid === this.iid));
  }

  github() { return (this.detail?.forge ?? this.list?.forge) === "github"; }

  ref(iid) { return `${this.github() ? "#" : "!"}${iid}`; }

  submit(cx) {
    const n = this.detail?.drafts?.length ?? 0;
    if (!n) { this.say("No drafts to publish."); return; }
    if (this.confirm?.what !== "submit" || Date.now() - this.confirm.at > CONFIRM_MS) {
      this.confirm = { what: "submit", at: Date.now() };
      this.say(`Press S again to publish ${n} draft${n === 1 ? "" : "s"}. Everyone on the request will see ${n === 1 ? "it" : "them"}.`);
      return;
    }
    this.confirm = null;
    this.act(cx, "Publishing…", ["submit", this.folder, String(this.detail.mr.iid)], `Published ${n} comment${n === 1 ? "" : "s"}.`);
  }

  /** Shows the request's pipeline in this space's CI tab (ci-review.org), found by its head commit. */
  openCi() {
    const mr = this.detail?.mr;
    if (!mr) return;
    const name = `CI · ${String(this.folder ?? "").split("/").filter(Boolean).pop()}`;
    const tab = spaces().find((x) => x.id === this.space)?.tabs.find((x) => x.name === name);
    if (!tab) { this.say("This space has no CI tab: open one from the + menu."); return; }
    setShared("ci.open", { space: this.space, folder: this.folder, sha: mr.sha ?? null, url: mr.pipeline_url ?? null, at: Date.now() });
    run("tab.select", { id: tab.id });
  }

  tuicr() {
    const mr = this.detail?.mr;
    if (!mr) return;
    const name = `${this.ref(mr.iid)} review`;
    const tab = spaces().find((x) => x.id === this.space)?.tabs.find((x) => x.name === name);
    if (tab) run("tab.select", { id: tab.id });
    else run("tab.new", { name, space: this.space || undefined, folder: this.folder, argv: ["tuicr", "pr", mr.url] });
  }

  key(e, cx) {
    if (this.editing) {
      if (e.key === "escape") { this.cancel(cx); cx.stop_propagation(); }
      else if (e.key === "enter" && (e.modifiers.platform || e.modifiers.control)) { this.save(cx); cx.stop_propagation(); }
      return;
    }
    const m = e.modifiers;
    if (m.platform || m.alt) return;
    const named = e.key.length > 1 && e.key !== "space";
    const k = m.control ? `ctrl-${e.key}` : e.key === "tab" ? (m.shift ? "shift-tab" : "tab") : named ? e.key : (e.key_char ?? e.key);
    const prefix = this.prefix;
    this.prefix = null;
    let handled = true;
    const mrs = this.ordered();
    const step = (dir) => {
      if (!mrs.length) return;
      const at = mrs.findIndex((x) => x.iid === this.iid);
      const next = mrs[((at < 0 ? 0 : at + dir) + mrs.length) % mrs.length];
      this.pick = mrs.indexOf(next);
      this.open(cx, next.iid);
    };
    if (prefix === "]" || prefix === "[") {
      const dir = prefix === "]" ? 1 : -1;
      if (k === "f") this.seek(dir, (r) => r.kind === "file");
      else if (k === "c") this.seek(dir, (r, i) => this.isChange(r, i));
      else if (k === "t") this.seek(dir, (r) => (r.kind === "note" || r.kind === "draft") && r.head);
      else handled = false;
    } else if (prefix === "g" && k === "x") {
      this.openLink();
    } else if (prefix === "g" && k === "g") {
      if (this.side === "list") this.pick = 0; else this.go(0);
    } else if (k === "]" || k === "[" || k === "g") {
      this.prefix = k;
    } else if (k === "tab") step(1);
    else if (k === "shift-tab") step(-1);
    else if (k === "R") { this.loadList(cx); this.loadDetail(cx, true); this.say("Refreshing…"); }
    else if (k === "o") { const url = this.side === "list" ? mrs[this.pick]?.url : this.detail?.mr.url; if (url) exec("open", [url]).catch(() => {}); }
    else if (k === "t") this.tuicr();
    else if (k === "P") this.openCi();
    else if (k === "N") step(1);
    else if (k === "E") step(-1);
    else if (k === "b") this.toggleBar();
    else if (k === "f") this.showBar(this.side === "list" && this.barView === "files" ? "mrs" : "files");
    else if (k === "escape") { this.visual = null; this.confirm = null; this.flash = null; if (this.side === "list") this.side = "diff"; }
    else if (this.side === "list" && this.filesShown()) {
      const files = this.orderedFiles();
      const picked = files[this.filePick];
      if (k === "n" || k === "down") this.filePick = Math.min(files.length - 1, this.filePick + 1);
      else if (k === "e" || k === "up") this.filePick = Math.max(0, this.filePick - 1);
      else if (k === "G") this.filePick = Math.max(0, files.length - 1);
      else if (k === "m" && picked) {
        // The next file to review slides up into its place, so the pick stays.
        this.markRead(picked.fi);
      }
      else if ((k === "i" || k === "enter" || k === "right") && picked) { this.showFile(picked.fi); this.side = "diff"; }
      else handled = false;
    } else if (this.side === "list") {
      if (k === "n" || k === "down") this.pick = Math.min(mrs.length - 1, this.pick + 1);
      else if (k === "e" || k === "up") this.pick = Math.max(0, this.pick - 1);
      else if (k === "G") this.pick = Math.max(0, mrs.length - 1);
      else if (k === "i" || k === "enter" || k === "right") { if (mrs[this.pick]) this.open(cx, mrs[this.pick].iid); this.side = "diff"; }
      else handled = false;
    } else if (k === "h" || k === "left") this.sideways(-1);
    else if (k === "i" || k === "right") this.sideways(1);
    else if (k === "n" || k === "down") this.go(this.cur + 1);
    else if (k === "e" || k === "up") this.go(this.cur - 1);
    else if (k === "ctrl-d") this.pageBy(1);
    else if (k === "ctrl-u") this.pageBy(-1);
    else if (k === "G") this.go(this.rows.length - 1);
    else if (k === "v" || k === "V") this.visual = this.visual == null ? this.cur : null;
    else if (k === "enter" && this.row()?.kind === "since" && this.row().file != null) this.showFile(this.row().file);
    else if (k === "c") this.startComment(cx);
    else if (k === "C") this.startComment(cx, true);
    else if (k === "r") this.startReply(cx);
    else if (k === "x") this.resolve(cx);
    else if (k === "m") this.markRead();
    else if (k === "w") this.toggleWrap();
    else if (k === ">" || k === "<") {
      if (this.wrap) this.say("Lines wrap: w turns that off to move them sideways.");
      else this.hoff = Math.max(0, Math.min(Math.max(0, this.longest - 20), this.hoff + (k === ">" ? 16 : -16)));
    }
    else if (k === "D") this.dropDraft(cx);
    else if (k === "a") this.approve(cx);
    else if (k === "S") this.submit(cx);
    else if (k === "y") {
      const a = this.anchor();
      if (a?.path) { cx.write_to_clipboard(`${a.path}:${a.new ?? a.old ?? 1}`); this.say(`Copied ${a.path}:${a.new ?? a.old ?? 1}`); }
    } else handled = false;
    if (handled || this.prefix) { cx.stop_propagation(); cx.notify(); }
  }

  mrRow(m, i, t) {
    const pipe = pipelineMark(t, m.pipeline);
    const current = m.iid === this.iid;
    const picked = this.side === "list" && i === this.pick;
    const moved = movedSinceApproval(m);
    const approval = moved && !m.approved_by_me ? { text: "re-approve", color: t.blocked }
      : moved ? { text: "changed since your approval", color: t.working }
      : m.approved ? { text: "approved", color: t.done } : m.approvals_left ? { text: `${m.approvals_left} to approve`, color: t.dim } : null;
    return v_flex().id(`mr-${m.iid}`).px(10).py(6).gap(2).rounded(7).cursor_pointer().flex_none()
      .when(current, (el) => el.bg(t.selected))
      .when(picked, (el) => el.border_1().border_color(t.accent))
      .hover((s) => s.bg(t.hover))
      .on_click((_e, cx) => { this.pick = i; this.open(cx, m.iid); this.side = "diff"; this.handle.focus(); cx.notify(); })
      .child(h_flex().gap(6).items_center().min_w(0)
        .when(this.unseen(m), (el) => el.child(div().flex_none().size(7).rounded(4).bg(t.accent)))
        .child(div().flex_none().text_size(11).text_color(t.dim).child(this.ref(m.iid)))
        .when(m.draft, (el) => el.child(div().flex_none().px(4).rounded(3).border_1().border_color(t.border).text_size(10).text_color(t.dim).child("Draft")))
        .child(div().flex_1().min_w(0).truncate().text_size(12).child(m.title)))
      .child(h_flex().gap(8).items_center().text_size(11).text_color(t.dim).min_w(0)
        .child(div().truncate().min_w(0).child(m.author))
        .when(Boolean(pipe), (el) => el.child(div().flex_none().text_color(pipe.color).child(pipe.text)))
        .when(Boolean(approval), (el) => el.child(div().flex_none().text_color(approval.color).child(approval.text)))
        .when(m.unresolved > 0, (el) => el.child(div().flex_none().text_color(t.working).child(`${m.unresolved} open`)))
        .child(div().flex_none().text_color(t.ansi2).child(`+${m.add ?? 0}`))
        .child(div().flex_none().text_color(t.ansi1).child(`−${m.del ?? 0}`))
        .child(div().flex_1())
        .child(div().flex_none().child(age(m.updated))));
  }

  fileRow(x, i, t) {
    const f = x.f;
    const picked = this.side === "list" && i === this.filePick;
    const here = this.row()?.file === x.fi;
    const parsed = this.detail.files[x.fi];
    const status = parsed.status;
    const color = status === "A" ? t.ansi2 : status === "D" ? t.ansi1 : t.working;
    const parts = f.new_path.split("/");
    const name = parts.pop();
    return h_flex().id(`f-${x.fi}`).px(10).py(4).gap(8).items_center().rounded(6).cursor_pointer().flex_none().min_w(0)
      .when(here, (el) => el.bg(t.selected))
      .when(picked, (el) => el.border_1().border_color(t.accent))
      .hover((st) => st.bg(t.hover))
      .on_click((_e, cx) => { this.filePick = i; this.showFile(x.fi); this.side = "diff"; this.handle.focus(); cx.notify(); })
      .child(div().w(10).flex_none().text_size(11).text_color(x.read ? t.done : color).child(x.read ? "✓" : status))
      .child(v_flex().flex_1().min_w(0)
        .child(div().truncate().text_size(12).text_color(x.read ? t.dim : t.foreground).child(name))
        .when(parts.length > 0, (el) => el.child(div().truncate().text_size(10.5).text_color(t.dim).child(parts.join("/")))));
  }

  listPane(t) {
    const files = this.filesShown();
    const chip = (id, label, on) => div().id(`bar-${id}`).px(8).py(2).rounded(5).cursor_pointer().text_size(12)
      .when(on, (el) => el.bg(t.selected).font_semibold())
      .when(!on, (el) => el.text_color(t.dim))
      .hover((st) => st.bg(t.hover))
      .on_click((_e, cx) => { this.showBar(id); this.handle.focus(); cx.notify(); })
      .child(label);
    const d = this.detail;
    const head = h_flex().h(36).flex_none().px(8).gap(4).items_center().border_b(1).border_color(t.border)
      .child(chip("mrs", `Requests${this.list ? ` · ${this.list.mrs.length}` : ""}`, !files))
      .child(chip("files", `Files${d ? ` · ${this.readCount()}/${d.files.length}` : ""}`, files))
      .child(div().flex_1())
      .when(this.loadingList, (el) => el.child(div().text_size(11).text_color(t.dim).child("…")))
      .when(!files && this.listAt > 0, (el) => el.child(div().text_size(11).text_color(t.dim).child(age(new Date(this.listAt).toISOString()))));
    let blocks, empty;
    if (files) {
      let i = 0;
      blocks = this.fileGroups().map((g) => {
        if (!g.items.length) return null;
        return v_flex().gap(1).flex_none()
          .child(div().px(10).pt(10).pb(4).text_size(11).text_color(t.muted).child(`${g.label} · ${g.items.length}`))
          .children(g.items.map((x) => this.fileRow(x, i++, t)));
      }).filter(Boolean);
      empty = !d ? "Pick a request to see its files." : !d.files.length ? "No files changed." : null;
    } else {
      const mrs = this.ordered();
      let i = 0;
      blocks = GROUPS.map((g) => {
        const items = this.groupItems(g);
        if (!items.length) return null;
        return v_flex().gap(2).flex_none()
          .child(div().px(10).pt(10).pb(4).text_size(11).text_color(t.muted).child(`${g.label} · ${items.length}`))
          .children(items.map((m) => this.mrRow(m, i++, t)));
      }).filter(Boolean);
      empty = this.listError ? this.listError
        : !this.list ? (this.folder ? "Loading merge requests…" : "No folder for this tab.")
        : this.list.unsupported ? "Only GitLab repositories for now."
        : !mrs.length ? "No open merge requests." : null;
    }
    return v_flex().w(320).flex_none().h_full().min_h(0).border_r(1).border_color(t.border)
      .child(head)
      .child(div().flex_1().min_h(0).relative()
        .child(v_flex().id(files ? "mrs-files" : "mrs-list").absolute().inset_0().overflow_y_scroll().px(6).pb(8).children(blocks)
          .when(Boolean(empty), (el) => el.child(div().p(12).text_size(12).text_color(!files && this.listError ? t.blocked : t.dim).child(empty))))
        .child(Scrollbar.vertical(files ? "mrs-files" : "mrs-list").absolute().inset_0()));
  }

  header(t) {
    const d = this.detail;
    if (!d) return null;
    const mr = d.mr;
    const pipe = pipelineMark(t, mr.pipeline);
    const drafts = d.drafts?.length ?? 0;
    const open = (d.threads ?? []).filter((x) => x.resolvable && !x.resolved).length;
    const chip = (text, color) => div().flex_none().px(6).py(1).rounded(4).border_1().border_color(t.border).text_size(11).text_color(color ?? t.dim).child(text);
    const sa = d.since_approval;
    const n = sa?.commits?.length ?? 0;
    const since = !sa || sa.same ? null
      : { text: `${sa.reset ? "re-approve · " : ""}${sa.unknown ? "changed" : `${n} commit${n === 1 ? "" : "s"}`} since your approval`, color: sa.reset ? t.blocked : t.working };
    return v_flex().flex_none().px(14).py(8).gap(4).border_b(1).border_color(t.border)
      .child(h_flex().gap(8).items_center().min_w(0)
        .child(div().flex_none().text_color(t.dim).child(this.ref(mr.iid)))
        .child(div().flex_1().min_w(0).truncate().font_semibold().child(mr.title)))
      .child(h_flex().gap(6).items_center().min_w(0).text_size(11).text_color(t.dim)
        .child(div().flex_none().child(mr.author_name || mr.author))
        .child(div().min_w(0).truncate().child(`${mr.source} → ${mr.target}`))
        .child(div().flex_1())
        .when(Boolean(pipe), (el) => el.child(chip(`${pipe.text} ${pipe.label.replace(/^pipeline /, "")}`, pipe.color)))
        .child(mr.approved_by_me ? chip("you approved", t.done)
          : mr.approved ? chip(`approved${mr.approved_by.length ? ` by ${mr.approved_by.join(", ")}` : ""}`, t.done)
          : chip(mr.approvals_left ? `${mr.approvals_left} approval${mr.approvals_left === 1 ? "" : "s"} to go` : "not approved"))
        .when(Boolean(since), (el) => el.child(chip(since.text, since.color)))
        .when(open > 0, (el) => el.child(chip(`${open} open thread${open === 1 ? "" : "s"}`, t.working)))
        .when(drafts > 0, (el) => el.child(chip(`${drafts} draft${drafts === 1 ? "" : "s"} · S publishes`, t.accent)))
        .when(d.files.length > 0, (el) => el.child(chip(`${this.readCount()}/${d.files.length} files · ${this.readPercent()}% read`, this.readCount() === d.files.length ? t.done : t.dim))));
  }

  diffRow(r, i, t, size) {
    const h = rowHeight(size);
    const cw = charWidth(size);
    const numW = Math.ceil(5 * cw);
    const at = i === this.cur && this.side === "diff";
    const lo = this.visual != null ? Math.min(this.visual, this.cur) : -1, hi = this.visual != null ? Math.max(this.visual, this.cur) : -1;
    const selected = i >= lo && i <= hi;
    const base = h_flex().id(`d-${i}`).w_full().h(h).flex_none().items_center().border_l(2).border_color(at ? t.accent : "#00000000")
      .when(selected, (el) => el.bg(t.accent + "26"));
    if (r.kind === "file") {
      const color = r.status === "A" ? t.ansi2 : r.status === "D" ? t.ansi1 : t.working;
      return base.bg(selected ? t.accent + "26" : t.raised).px(10).gap(8)
        .child(div().w(12).flex_none().text_color(color).child(r.status))
        .child(div().min_w(0).truncate().font_semibold().when(Boolean(r.read), (el) => el.text_color(t.dim)).child(r.from ? `${r.from} → ${r.path}` : r.path))
        .when(Boolean(r.since), (el) => el.child(div().flex_none().text_color(t.working).child("changed since your approval")))
        .when(Boolean(r.read), (el) => el.child(div().flex_none().text_color(t.done).child("✓ read · m to unfold")))
        .child(div().flex_none().text_color(t.ansi2).child(`+${r.add}`))
        .child(div().flex_none().text_color(t.ansi1).child(`−${r.del}`));
    }
    if (r.kind === "since") {
      return base.px(12).gap(8)
        .child(div().flex_none().text_color(t.working).child("↳"))
        .child(div().min_w(0).truncate().child(r.path))
        .child(div().flex_none().text_color(t.ansi2).child(`+${r.add}`))
        .child(div().flex_none().text_color(t.ansi1).child(`−${r.del}`))
        .when(at && r.file != null, (el) => el.child(div().flex_none().text_color(t.dim).child("Enter opens")));
    }
    if (r.kind === "hunk") return base.px(10).text_color(t.dim).bg(t.raised + "80").child(div().truncate().child(r.text));
    if (r.kind === "title") return base.px(10).font_semibold().text_color(t.muted).child(r.text);
    if (r.kind === "text") return base.px(12).text_color(t.dim).child(div().truncate().child(r.text || " "));
    if (r.kind === "md") {
      return base.px(12).when(r.block === "code" && !selected, (el) => el.bg(t.raised))
        .when(r.block === "heading" && !selected, (el) => el.bg(t.accent + "24"))
        .child(h_flex().flex_1().min_w(0).overflow_hidden().whitespace_nowrap()
          .when(Boolean(r.pre), (el) => el.child(div().flex_none().whitespace_nowrap().text_color(t.dim).child(r.pre)))
          .children(r.runs.map((x) => this.mdRun(x, t, size)))
          .when(!r.runs.length, (el) => el.child(" ")));
    }
    if (r.kind === "gap") return base;
    if (r.kind === "note" || r.kind === "draft") {
      const draft = r.kind === "draft";
      const indent = (r.reply ? 4 : 2) * cw + 2 * numW + 18;
      const tint = draft ? t.accent + "1f" : t.raised;
      const el = base.bg(selected ? t.accent + "26" : tint).pl(indent).pr(12).gap(8);
      if (r.head) {
        if (draft) return el.child(div().text_color(t.accent).font_semibold().child(r.reply ? "↳ your draft reply" : "your draft")).child(div().text_color(t.dim).child("· not published yet · D drops it"));
        return el.child(div().text_color(r.reply ? t.foreground : t.foreground).font_semibold().child(`${r.reply ? "↳ " : ""}${r.author}`))
          .child(div().text_color(t.dim).child(age(r.when)))
          .when(r.status === "open", (x) => x.child(div().text_color(t.working).child("open")))
          .when(r.status === "resolved", (x) => x.child(div().text_color(t.done).child("resolved")));
      }
      return el.child(div().truncate().text_color(r.resolved ? t.dim : t.foreground).child(r.text || " "));
    }
    const tint = r.sign === "+" ? t.ansi2 + "1c" : r.sign === "-" ? t.ansi1 + "1c" : null;
    return base.when(Boolean(tint) && !selected, (el) => el.bg(tint)).gap(0)
      .child(div().w(numW).flex_none().text_right().text_color(t.dim).child(r.old == null || r.cont ? "" : String(r.old)))
      .child(div().w(numW).flex_none().text_right().text_color(t.dim).child(r.new == null || r.cont ? "" : String(r.new)))
      .child(div().w(Math.ceil(2.5 * cw)).flex_none().text_right().text_color(r.sign === "+" ? t.ansi2 : r.sign === "-" ? t.ansi1 : t.dim).child(r.cont ? "↪" : r.sign === " " ? "" : r.sign))
      .child(this.code(r, t));
  }

  mdRun(x, t, size) {
    const url = x.url && this.linkUrl(x.url);
    const color = url ? t.accent : x.code ? t.ansi3 : x.heading ? t.accent : x.dim || x.quote ? t.dim : t.foreground;
    return div().flex_none().whitespace_nowrap().text_color(color)
      .when(Boolean(x.bold), (el) => el.font_bold())
      .when(x.heading <= 2, (el) => el.text_size(Math.round(size * 1.15)))
      .when(Boolean(x.italic || x.quote), (el) => el.italic())
      .when(Boolean(x.strike), (el) => el.line_through())
      .when(Boolean(x.code) && !x.url, (el) => el.bg(t.raised))
      .when(Boolean(url), (el) => el.underline())
      .child(x.text);
  }

  /** Rows in the diff list can't hold clickable elements: links open with gx. */
  openLink() {
    const url = (this.row()?.runs ?? []).map((x) => x.url && this.linkUrl(x.url)).find(Boolean);
    if (url) exec("open", [url]).catch(() => {});
    else this.say("No link on this line.");
  }

  /** GitLab's /uploads/ links are under the project; other paths under the host. */
  linkUrl(url) {
    if (/^https?:\/\//.test(url)) return url;
    const mr = this.detail?.mr.url ?? "";
    if (url.startsWith("/uploads/") && mr.includes("/-/")) return mr.replace(/\/-\/.*$/, "") + url;
    const origin = /^https?:\/\/[^/]+/.exec(mr)?.[0];
    return origin && url.startsWith("/") ? origin + url : null;
  }

  code(r, t) {
    if (r.runs === undefined) {
      const runs = r.hl ? colourRuns(r.hl) : null;
      r.runs = runs && runs.map((x) => x.text).join("") === r.text ? runs : null;
    }
    // The part of the line this row shows: its piece of a wrapped line, or
    // the line from the sideways offset on.
    const from = r.from ?? (this.wrap ? 0 : this.hoff);
    const to = r.to ?? Infinity;
    if (!r.runs) return div().pl(8).flex_1().min_w(0).overflow_hidden().whitespace_nowrap().child(r.text.slice(from, to) || " ");
    const parts = [];
    let at = 0;
    for (const x of r.runs) {
      const a = Math.max(from, at), b = Math.min(to, at + x.text.length);
      if (a < b) parts.push({ ...x, text: x.text.slice(a - at, b - at) });
      at += x.text.length;
    }
    return h_flex().pl(8).flex_1().min_w(0).overflow_hidden().whitespace_nowrap()
      .children(parts.map((x) => div().flex_none().whitespace_nowrap()
        .when(x.colour != null, (el) => el.text_color(t[`ansi${x.colour}`]))
        .when(x.bold, (el) => el.font_bold())
        .child(x.text)));
  }

  diffPane(t) {
    const size = settings().font_size;
    const d = this.detail;
    const flash = this.busy ? { text: this.busy, error: false } : this.flash;
    const message = this.detailError ?? (!d ? (this.loadingDetail ? "Loading the merge request…" : this.iid == null ? (this.list && !this.ordered().length ? "No open merge requests." : "Pick a merge request.") : "") : null);
    return v_flex().flex_1().min_w(0).h_full().min_h(0)
      .child(this.header(t) ?? div())
      .child(this.fileBar(t) ?? div())
      .child(div().id("mrs-diff-box").flex_1().min_h(0).relative().font_family(settings().font_family ?? "JetBrains Mono").text_size(size)
        .on_scroll_wheel((_e, cx) => cx.notify())
        .on_size_change((s, cx) => {
          const zoom = settings().zoom || 1;
          const height = Math.floor(s.height / zoom);
          const cols = Math.floor((s.width / zoom - 2 * Math.ceil(5 * charWidth(size)) - 60) / charWidth(size));
          const grown = height !== this.height;
          this.height = height;
          if (Math.abs(cols - this.cols) >= 4) {
            const a = this.anchor();
            this.cols = cols;
            if (this.detail) { this.build(); this.restore(a); }
            cx.notify();
          } else if (grown) cx.notify();
        })
        .when(Boolean(message), (el) => el.child(div().p(14).text_size(12).text_color(this.detailError ? t.blocked : t.dim).child(message)))
        .when(Boolean(d), (el) => el
          .child(v_virtual_list("mrs-diff", this.rows.length, rowHeight(size), (i) => String(i),
            (range) => this.rows.slice(range.start, range.end).map((r, k) => this.diffRow(r, range.start + k, t, size))).track_scroll(this.scroll).w_full().h(this.height || 0)
            .on_item_click((key, cx) => {
              this.side = "diff";
              const r = this.rows[Number(key)];
              if (r?.kind === "since" && r.file != null) this.showFile(r.file);
              else this.go(Number(key));
              this.handle.focus();
              cx.notify();
            }))
          .child(Scrollbar.vertical("mrs-diff").viewport_from_layout().absolute().inset_0())))
      .when(Boolean(this.editing), (el) => el.child(v_flex().flex_none().p(10).gap(6).border_t(1).border_color(t.border).bg(t.raised)
        .child(h_flex().gap(8).text_size(11)
          .child(div().text_color(t.foreground).font_semibold().child(this.editing?.label ?? ""))
          .child(div().flex_1())
          .child(div().text_color(t.dim).child("⌘↵ saves a draft · esc cancels")))
        .child(div().rounded(7).border_1().border_color(t.accent).bg(t.background).p(6)
          .child(Textarea.new(this.editor).w_full().text_size(12).text_color(t.foreground)))))
      .child(h_flex().flex_none().h(26).px(12).gap(10).items_center().border_t(1).border_color(t.border).text_size(11)
        .child(div().flex_1().min_w(0).truncate().text_color(flash?.error ? t.blocked : flash ? t.foreground : t.dim)
          .child(flash?.text ?? (this.visual != null ? "Selecting: c comments on the selection, v or esc stops" : this.prefix === "g" ? "g…  g top · x opens the line's link" : this.prefix ? `${this.prefix}…  f file · c change · t thread` : this.side === "list" ? LIST_HINTS : HINTS))));
  }

  render(cx) {
    const t = theme();
    if (!checking() && !this.editing && this.requested()) cx.spawn(async (cx) => this.takeRequest(cx));
    return h_flex().id("mrs").size_full().min_h(0).overflow_hidden().bg(t.background).text_color(t.foreground).text_size(13)
      .track_focus(this.handle)
      .on_key_down((e, cx) => this.key(e, cx))
      .on_mouse_down("left", (_e, cx) => { if (!this.editing) this.handle.focus(); if (Date.now() - this.listAt > STALE_MS) this.loadList(cx, true); })
      .when(this.bar, (el) => el.child(this.listPane(t)))
      .child(this.diffPane(t));
  }
}
