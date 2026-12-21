'use strict';
// Novrin Memory Guard for Mac: the logic, ported from linux/share/novrin_memory_guard (see docs/cli.md).
// Pure functions only (no Electron), so node --test can pin them.

const fs = require('fs');
const path = require('path');

const GB = 1024 ** 3;

// --- words (fmt.py) ---------------------------------------------------------------------------------
const gb = (n) => ((n || 0) / GB).toFixed(1);
const size = (n) => `${gb(n)} GB`;
const freed = (n) => ((n || 0) < GB / 20 ? 'under 0.1 GB' : size(n));
const pct = (x) => (x == null ? 'unknown' : `${Math.round(x)}%`);
const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;
function join(items) {
  if (items.length <= 1) return items.join('');
  return `${items.slice(0, -1).join(', ')} and ${items[items.length - 1]}`;
}

// --- readers ----------------------------------------------------------------------------------------
/** `sysctl a b c` output -> {name: value string}. */
function parseSysctl(text) {
  const out = {};
  for (const line of (text || '').split('\n')) {
    const m = line.match(/^([\w.]+):\s*(.*)$/);
    if (m) out[m[1]] = m[2].trim();
  }
  return out;
}

/** vm_stat output -> {pageSize, <key>: pages}; keys are camel-cased ("Pages wired down" -> wiredDown). */
function parseVmStat(text) {
  const out = { pageSize: null };
  const head = (text || '').match(/page size of (\d+) bytes/);
  if (head) out.pageSize = Number(head[1]);
  for (const line of (text || '').split('\n')) {
    const m = line.match(/^"?([A-Za-z][A-Za-z -]*?)"?:\s+(\d+)\.?$/);
    if (!m) continue;
    const words = m[1].replace(/^Pages /, '').split(/[ -]+/);
    const key = words.map((w, i) => (i ? w[0].toUpperCase() + w.slice(1) : w.toLowerCase())).join('');
    out[key] = Number(m[2]);
  }
  return out;
}

/** "total = 2048.00M  used = 1024.50M  free = …" -> {total, used} bytes; {0,0} when unreadable. */
function parseSwapUsage(text) {
  const unit = { K: 2 ** 10, M: 2 ** 20, G: 2 ** 30 };
  const get = (k) => {
    const m = (text || '').match(new RegExp(`${k}\\s*=\\s*([\\d.]+)([KMG])`));
    return m ? Math.round(Number(m[1]) * unit[m[2]]) : 0;
  };
  return { total: get('total'), used: get('used') };
}

/** Memory from hw.memsize and vm_stat: available = free + inactive + speculative pages (what the
 * system can hand a new app without squeezing anything); compressed = pages the compressor holds. */
function memory(totalBytes, vm) {
  const page = vm.pageSize || 16384;
  const total = Number(totalBytes) || 0;
  const available = Math.min(total, ((vm.free || 0) + (vm.inactive || 0) + (vm.speculative || 0)) * page);
  return {
    total, available, used: Math.max(0, total - available),
    compressed: (vm.occupiedByCompressor || 0) * page,
    compressedOriginal: (vm.storedInCompressor || 0) * page,
  };
}

/** kern.memorystatus_vm_pressure_level: 1 normal, 2 warn, 4 critical -> ok / mild / high (null unknown). */
function pressureWord(levelNumber) {
  return { 1: 'ok', 2: 'mild', 4: 'high' }[Number(levelNumber)] || null;
}

const LEVELS = ['ok', 'mild', 'high'];
/** ok, mild or high: macOS's own pressure level, raised by the Linux free-memory rules
 * (high under 5% available, mild under 10%). */
function level(mem, pressure) {
  let byFree = 'ok';
  if (mem.total && mem.available < 0.05 * mem.total) byFree = 'high';
  else if (mem.total && mem.available < 0.10 * mem.total) byFree = 'mild';
  const byMac = pressureWord(pressure) || 'ok';
  return LEVELS[Math.max(LEVELS.indexOf(byFree), LEVELS.indexOf(byMac))];
}

// --- apps (units.py, for processes) -----------------------------------------------------------------
/** `ps -axo pid=,ppid=,uid=,rss=,lstart=,comm=` -> [{pid, ppid, uid, bytes, start, comm}] (rss is KiB;
 * start is the process start time as ps prints it, '' when the line has none). */
function parsePs(text) {
  const out = [];
  for (const line of (text || '').split('\n')) {
    const m = line.match(/^\s*(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(?:([A-Z][a-z]{2}\s+[A-Z][a-z]{2}\s+\d{1,2}\s+\d\d:\d\d:\d\d\s+\d{4})\s+)?(.+)$/);
    if (m) out.push({ pid: +m[1], ppid: +m[2], uid: +m[3], bytes: +m[4] * 1024, start: (m[5] || '').replace(/\s+/g, ' '), comm: m[6].trim() });
  }
  return out;
}

/** The outermost .app bundle a path is inside ("/Applications/Google Chrome.app/…/Helper.app/…"
 * gives "/Applications/Google Chrome.app"), or null. */
function bundleOf(comm) {
  const i = comm.indexOf('.app/');
  if (i >= 0) return comm.slice(0, i + 4);
  return comm.endsWith('.app') ? comm : null;
}

const SYSTEM_PREFIXES = ['/System/Library/', '/usr/', '/sbin/', '/bin/', '/Library/Apple/', '/private/', '/Library/Developer/'];
const isSystemPath = (p) => !p.startsWith('/') || SYSTEM_PREFIXES.some((s) => p.startsWith(s));
// Terminals are never offered for closing: quitting one ends everything running in it.
const TERMINALS = new Set(['Terminal', 'iTerm', 'iTerm2', 'Ghostty', 'kitty', 'Alacritty', 'WezTerm', 'Warp',
  'Hyper', 'Tabby', 'Rio']);
const TERMINAL_IDS = new Set(['com.apple.Terminal', 'com.googlecode.iterm2', 'dev.warp.Warp-Stable', 'net.kovidgoyal.kitty',
  'org.alacritty', 'com.github.wez.wezterm', 'co.zeit.hyper', 'com.mitchellh.ghostty', 'dev.commandline.waveterm',
  'com.termius-dmg.mac']);

/** Groups the user's processes by app, largest first. Each process joins the nearest ancestor (by ppid)
 * that runs from an app bundle, so helpers and anything started from an app (a terminal's shells) count
 * with it. Other users' processes are never listed; system processes and processes outside an app
 * bundle are listed for information but never closable (as in Linux units.classify); Memory Guard itself
 * (`selfPid` and its descendants) is never listed. `idOf(bundlePath)` gives a bundle id or null. */
function groups(procs, uid, idOf = () => null, selfPid = null) {
  const byPid = new Map(procs.map((p) => [p.pid, p]));
  const isSelf = (p) => {
    for (let q = p, n = 0; q && n < 64; q = byPid.get(q.ppid), n++) if (q.pid === selfPid) return true;
    return false;
  };
  const own = (p) => {
    for (let q = p, n = 0; q && n < 64; q = byPid.get(q.ppid), n++) {
      const b = bundleOf(q.comm);
      if (b && q.uid === uid) return b;
      if (q.ppid <= 1) break;
    }
    return null;
  };
  const by = new Map();
  for (const p of procs) {
    if (p.uid !== uid || (selfPid != null && isSelf(p))) continue;
    const bundle = own(p);
    let g;
    if (bundle) {
      const name = path.basename(bundle, '.app');
      const system = isSystemPath(bundle);
      const bid = idOf(bundle);
      const terminal = TERMINAL_IDS.has(bid) || TERMINALS.has(name);
      const id = bid || name.replace(/[^A-Za-z0-9._@+-]/g, '-');
      const kind = system ? 'service' : 'app';
      const closable = !system && !terminal;
      g = by.get(id) || { id, name, kind, bundle, bytes: 0, pids: [], closable,
        reason: closable ? null : system ? 'service' : 'terminal' };
    } else {
      const name = path.basename(p.comm);
      const system = isSystemPath(p.comm);
      const id = `process:${p.comm}`;
      g = by.get(id) || { id, name, kind: system ? 'service' : 'process', bundle: null, exe: p.comm, bytes: 0,
        pids: [], closable: false, reason: 'service' };
    }
    g.bytes += p.bytes;
    g.pids.push(p.pid);
    by.set(g.id, g);
  }
  return [...by.values()].sort((a, b) => b.bytes - a.bytes || (a.id < b.id ? -1 : 1));
}

/** The word used in "Quit Chrome" and "Chrome, 4.1 GB": the word of the name matching the last part
 * of the id ("Google Chrome", com.google.Chrome), else the first word of the name. */
function shortName(g) {
  const words = g.name.split(/\s+/);
  const last = g.id.split('.').pop().toLowerCase();
  return words.find((w) => w.toLowerCase() === last) || words[0] || g.name;
}

/** Adds `budget` and `over` to each group; returns the ids over budget, largest first. */
function budgeted(grps, budgets) {
  for (const g of grps) {
    g.budget = budgets[g.id] ?? null;
    g.over = g.budget != null && g.bytes > g.budget;
  }
  return grps.filter((g) => g.over).map((g) => g.id);
}

// --- settings (settings.py) -------------------------------------------------------------------------
const ID_RE = /^[A-Za-z0-9][A-Za-z0-9._@+-]{0,199}$/;
const MIN_BUDGET = 256 * 2 ** 20;
const MAX_BUDGET = 1024 * 2 ** 30;
const DEFAULTS = { warnLow: true, muted: [], budgets: {} };

/** Every field checked on its own; anything wrong is replaced by its default. */
function cleanSettings(data) {
  const d = data && typeof data === 'object' && !Array.isArray(data) ? data : {};
  const out = { warnLow: typeof d.warnLow === 'boolean' ? d.warnLow : DEFAULTS.warnLow };
  out.muted = Array.isArray(d.muted) ? [...new Set(d.muted.filter((m) => typeof m === 'string' && ID_RE.test(m)))].sort() : [];
  out.budgets = {};
  if (d.budgets && typeof d.budgets === 'object' && !Array.isArray(d.budgets)) {
    for (const k of Object.keys(d.budgets).sort()) {
      const v = d.budgets[k];
      if (ID_RE.test(k) && Number.isInteger(v) && v >= MIN_BUDGET && v <= MAX_BUDGET) out.budgets[k] = v;
    }
  }
  return out;
}
function loadSettings(dir) {
  try { return cleanSettings(JSON.parse(fs.readFileSync(path.join(dir, 'settings.json'), 'utf8'))); }
  catch { return cleanSettings({}); }
}
/** Applies one change from the window to the settings just read from disk. The window never sends a whole
 * muted list (it may be stale: a notification can mute an app meanwhile); it sends `unmute: id`. */
function applyChange(s, change) {
  const { unmute, muted, ...rest } = change || {};
  const out = { ...s, ...rest };
  if (typeof unmute === 'string') out.muted = s.muted.filter((id) => id !== unmute);
  return out;
}
function saveSettings(dir, data) {
  const clean = cleanSettings(data);
  writeJson(dir, 'settings.json', clean);
  return clean;
}
function writeJson(dir, name, data) {
  fs.mkdirSync(dir, { recursive: true });
  const target = path.join(dir, name);
  const tmp = `${target}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(data, null, 1));
  fs.renameSync(tmp, target);
}

// --- log (state.py): log.jsonl rotated to log.1.jsonl at 10 MB ---------------------------------------
const LOG_LIMIT = 10 * 1024 * 1024;
function isoTime(t = Date.now()) {
  const d = new Date(t);
  const off = -d.getTimezoneOffset();
  const pad = (n) => String(Math.floor(Math.abs(n))).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}:`
    + `${pad(d.getSeconds())}${off >= 0 ? '+' : '-'}${pad(off / 60)}:${pad(off % 60)}`;
}
function appendLog(dir, entry, limit = LOG_LIMIT) {
  fs.mkdirSync(dir, { recursive: true });
  const target = path.join(dir, 'log.jsonl');
  try { if (fs.statSync(target).size >= limit) fs.renameSync(target, path.join(dir, 'log.1.jsonl')); } catch { /* new log */ }
  const fd = fs.openSync(target, 'a');
  try { fs.writeSync(fd, `${JSON.stringify(entry)}\n`); if (entry.kind !== 'snapshot') fs.fsyncSync(fd); }
  finally { fs.closeSync(fd); }
}
/** Entries of the last `days` days, newest first, at most `limit`. */
function readLog(dir, days, now = Date.now(), limit = 500) {
  const cutoff = now - days * 86400e3;
  const out = [];
  for (const name of ['log.1.jsonl', 'log.jsonl']) {
    let text = '';
    try { text = fs.readFileSync(path.join(dir, name), 'utf8'); } catch { continue; }
    for (const line of text.split('\n')) {
      let e;
      try { e = JSON.parse(line); } catch { continue; }
      const t = e && Date.parse(e.time);
      if (t >= cutoff) out.push([t, out.length, e]);
    }
  }
  out.sort((a, b) => b[0] - a[0] || b[1] - a[1]);
  return out.slice(0, limit).map((x) => x[2]);
}
function action(dir, kind, what, extra = {}) {
  appendLog(dir, { time: isoTime(), kind: 'action', action: kind, what, ...extra });
}

// --- growth (growth.py) ------------------------------------------------------------------------------
const KEEP = 35 * 60e3, WINDOW = 30 * 60e3, EVERY = 50e3, FRESH = 150e3;
const GROW_BY = Math.trunc(1.5 * GB), MIN_SIZE = 2 * GB, SHRINK = 256 * 2 ** 20;
/** Adds a sample [time, {id: bytes}] unless the newest is under 50 s old; keeps 35 minutes. */
function record(samples, grps, now) {
  const last = samples[samples.length - 1];
  if (last && now - last[0] >= 0 && now - last[0] < EVERY) return samples;
  const g = Object.fromEntries(grps.map((x) => [x.id, x.bytes]));
  return [...samples, [now, g]].filter((s) => now - s[0] >= 0 && now - s[0] <= KEEP);
}
const base = (samples, id, now) => samples.findIndex(([t, g]) => now - t >= WINDOW && id in g);
function grew(samples, id, nowBytes, now) {
  if (!samples.length || !(id in samples[samples.length - 1][1])) return null;
  const i = base(samples, id, now);
  return i < 0 ? null : nowBytes - samples[i][1][id];
}
function annotate(grps, samples, now) {
  const fresh = samples.length > 0 && now - samples[samples.length - 1][0] <= FRESH;
  for (const g of grps) g.grew = fresh ? grew(samples, g.id, g.bytes, now) : null;
}
/** The growing-app rule: grew ≥ 1.5 GB in 30 min, ≥ 2 GB now, no shrink over 256 MB between samples. */
function growing(samples, g, now) {
  if (g.kind !== 'app' || g.bytes < MIN_SIZE) return null;
  const by = grew(samples, g.id, g.bytes, now);
  if (by == null || by < GROW_BY) return null;
  let peak = null;
  for (const [, s] of samples.slice(base(samples, g.id, now))) {
    if (!(g.id in s)) continue;
    if (peak != null && peak - s[g.id] > SHRINK) return null;
    peak = peak == null ? s[g.id] : Math.max(peak, s[g.id]);
  }
  if (peak != null && peak - g.bytes > SHRINK) return null;
  return by;
}

// --- watch rules (daemon.py) ---------------------------------------------------------------------------
const NOTIFY_EVERY = 10 * 60e3, GROWING_EVERY = 2 * 3600e3, BUDGET_EVERY = 30 * 60e3, BUDGET_REARM = 0.9;
/** What to warn about now. `mem` = {notified, grown: {id: t}, budget: {id: t}, armed: {id: bool}} is
 * kept between calls (changed in place). Returns [{kind: 'low'|'growing'|'budget', title, body, group}]. */
function warnings(mem, { lvl, grps, samples, prefs, now }) {
  const out = [];
  if (lvl === 'high' && prefs.warnLow && (mem.notified == null || now - mem.notified >= NOTIFY_EVERY)) {
    mem.notified = now;
    const biggest = grps.slice(0, 3).map((g) => `${g.name} ${size(g.bytes)}`).join(', ') || 'nothing large';
    const group = grps.find((g) => g.closable && !prefs.muted.includes(g.id)) || null;
    out.push({ kind: 'low', title: 'Memory is running low', body: `Biggest now: ${biggest}.`, group });
  }
  mem.grown = mem.grown || {};
  for (const g of grps) {
    if (prefs.muted.includes(g.id)) continue;
    const last = mem.grown[g.id];
    if (last != null && now - last < GROWING_EVERY) continue;
    const by = growing(samples, g, now);
    if (by == null) continue;
    mem.grown[g.id] = now;
    out.push({ kind: 'growing', title: `${g.name} keeps growing`, group: g, grew: by,
      body: `${g.name} grew ${size(by)} in 30 minutes and now uses ${size(g.bytes)}. Quitting and reopening it gives the memory back.` });
  }
  mem.budget = mem.budget || {};
  mem.armed = mem.armed || {};
  for (const [id, budget] of Object.entries(prefs.budgets)) {
    const g = grps.find((x) => x.id === id);
    const used = g ? g.bytes : 0;
    if (used < BUDGET_REARM * budget) mem.armed[id] = true;
    if (!g || used <= budget || prefs.muted.includes(id) || mem.armed[id] === false) continue;
    const last = mem.budget[id];
    if (last != null && now - last < BUDGET_EVERY) continue;
    mem.armed[id] = false;
    mem.budget[id] = now;
    out.push({ kind: 'budget', title: `${g.name} is over its budget`, group: g, budget,
      body: `${g.name} uses ${size(used)}, over the ${size(budget)} budget you set.` });
  }
  return out;
}

// --- report (report.py) --------------------------------------------------------------------------------
/** warnings, slowdowns (times the logged level went to high from something else), quits. */
function history(entries) {
  const acts = (a) => entries.filter((e) => e.kind === 'action' && e.action === a).length;
  const timed = entries.filter((e) => e.kind === 'snapshot' && e.level)
    .map((e, i) => [Date.parse(e.time) || 0, i, e]).sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  let slowdowns = 0, prev = null;
  for (const [, , e] of timed) { if (e.level === 'high' && prev !== 'high') slowdowns++; prev = e.level; }
  return { warnings: acts('notify'), slowdowns, quits: acts('close') };
}

const TILES = ['memory', 'apps', 'swap', 'safety', 'history'];
const tile = (t, result, sub, tone, chip, steps) => ({ tile: t, result, sub, tone, chip, steps });
const HEADLINES = { ok: 'Memory is in good shape. Nothing needs you.',
  mild: 'Memory is tight. Quitting one app would help.', high: 'Memory is nearly full. Quit an app now.' };

/** The check-up: one tile per TILES entry and a headline, from a status object (see main.js status()). */
function check(st) {
  const { memory: mem, level: lvl, groups: grps, swap: sw, history: h } = st;
  const press = { ok: 'normal', mild: 'warn', high: 'critical' }[st.pressureLevel] || 'unknown';
  const [sub, tone, chip] = { ok: ['Pressure is low', 'ok', 'Healthy'], mild: ['Pressure is rising', 'attention', 'Tight'],
    high: ['Pressure is high', 'attention', 'Very tight'] }[lvl];
  const tiles = [tile('memory', `${size(mem.available)} free`, sub, tone, chip, [
    ['In use', `${gb(mem.used)} of ${size(mem.total)}`], ['macOS memory pressure', press],
    ['Compressed', size(mem.compressed)], ['Free for new apps', size(mem.available)]])];
  if (!grps.length) tiles.push(tile('apps', 'No apps found', 'Nothing to measure', 'ok', 'Normal', []));
  else {
    const top = grps[0];
    const c = st.overBudget.length ? 'Over budget' : top.bytes > 0.3 * (mem.total || 1) ? 'Large' : 'Normal';
    tiles.push(tile('apps', `${shortName(top)}, ${size(top.bytes)}`, `Biggest of ${plural(st.groupCount, 'app', 'apps')}`,
      c === 'Normal' ? 'ok' : 'attention', c, grps.slice(0, 4).map((g) => [g.name, size(g.bytes)])));
  }
  const ratio = mem.compressed ? `${(mem.compressedOriginal / mem.compressed).toFixed(1)} to 1` : 'none';
  const swSteps = [['Swap size', size(sw.total)], ['In use', size(sw.used)], ['Compression', ratio]];
  if (!sw.total) tiles.push(tile('swap', 'No swap', 'macOS adds swap when it needs it', 'ok', 'Fine', swSteps));
  else {
    const share = (100 * sw.used) / sw.total;
    const [t, c] = share < 50 ? ['ok', 'Fine'] : share < 80 ? ['attention', 'Filling'] : ['attention', 'Nearly full'];
    tiles.push(tile('swap', `${Math.round(share)}% used`, `${gb(sw.used)} of ${size(sw.total)}`, t, c, swSteps));
  }
  const watching = st.watching ? 'on' : 'off';
  const safetySteps = [['Memory Guard watching', watching], ['macOS pressure reading', st.pressureLevel ? 'on' : 'unknown'],
    ['Low-memory warnings', st.settings.warnLow ? 'on' : 'off']];
  if (!st.watching) tiles.push(tile('safety', 'Memory Guard is off', 'Part of the safety net is not running', 'attention', 'Off', safetySteps));
  else if (!st.pressureLevel) tiles.push(tile('safety', 'Could not read every part', 'Guard first, macOS last', 'unknown', 'Unknown', safetySteps));
  else tiles.push(tile('safety', 'All on', 'Guard first, macOS last', 'ok', 'On', safetySteps));
  tiles.push(tile('history', h.slowdowns ? plural(h.slowdowns, 'slowdown', 'slowdowns') : 'No freezes', 'in the last 7 days',
    h.warnings ? 'attention' : 'ok', h.warnings ? plural(h.warnings, 'warning', 'warnings') : 'Quiet',
    [['Slowdowns, last 7 days', String(h.slowdowns)], ['Warnings', String(h.warnings)], ['Apps quit', String(h.quits)]]));
  const looks = tiles.filter((t) => t.tone !== 'ok').length;
  let headline = HEADLINES[lvl];
  if (lvl === 'ok' && looks) headline = `Memory is in good shape. ${looks === 1 ? 'One thing needs' : `${looks} things need`} a look.`;
  return { tone: looks ? 'attention' : 'ok', headline, tiles };
}

/** "Explain a slowdown": the log around the slowdowns of the last `days` days, as plain lines. */
function explain(entries) {
  const lines = [];
  const sorted = [...entries].sort((a, b) => Date.parse(a.time) - Date.parse(b.time));
  let prev = null;
  for (const e of sorted) {
    if (e.kind === 'snapshot' && e.level === 'high' && prev !== 'high') {
      const top = (e.groups || []).slice(0, 3).map((g) => `${g.name} ${size(g.bytes)}`).join(', ') || 'nothing large';
      lines.push(`${e.time}: memory nearly full (${size(e.memory && e.memory.available)} free). Biggest: ${top}.`);
    }
    if (e.kind === 'snapshot') prev = e.level;
    if (e.kind === 'action') lines.push(`${e.time}: ${e.what}`);
  }
  return lines.length ? lines : ['No slowdowns or actions in the log.'];
}

module.exports = { GB, gb, size, freed, pct, plural, join, parseSysctl, parseVmStat, parseSwapUsage, memory,
  pressureWord, level, parsePs, bundleOf, isSystemPath, groups, shortName, budgeted, ID_RE, cleanSettings,
  loadSettings, applyChange, saveSettings, isoTime, appendLog, readLog, action, LOG_LIMIT, record, grew, annotate, growing,
  warnings, history, TILES, check, explain };
