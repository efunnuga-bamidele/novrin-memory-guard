'use strict';
// Scans and removals for the care sections, in the main process. The window only ever holds item ids: the
// paths, and the file identities seen at the scan, stay here and are checked again right before a removal.
const fs = require('fs');
const path = require('path');
const { Worker } = require('worker_threads');
const policy = require('./policy');
const { used, vault } = require('./walk');
const cloud = require('./cloud');

const GONE = 'It is no longer there.';
const PRIVATE = 'It can hold bookmarks or saved passwords, so it stays.';
const CHANGED = 'It changed since the scan. Scan again.';

function human(n) {
  if (n >= 1e9) return `${(n / 1e9).toFixed(1)} GB`;
  if (n >= 1e6) return `${Math.round(n / 1e6)} MB`;
  return `${Math.max(n > 0 ? 1 : 0, Math.round(n / 1e3))} KB`;
}

const identity = (st) => ({ dev: st.dev, ino: st.ino, dir: st.isDirectory(), size: st.size, mtime: st.mtimeMs });
/** Why the thing at item.path may not be removed now, or null. */
function recheck(item, home) {
  let st = null, error;
  try { st = fs.lstatSync(item.path); } catch (e) { error = e; }
  const no = policy.check(item.path, item.mode, home, st ? st.isDirectory() : undefined);
  if (no) return no;
  if (!st) return error.code === 'ENOENT' ? GONE : 'Memory Guard is not allowed to open it.';
  if (st.isSymbolicLink()) return 'It is a link, not the item itself.';
  let parent;
  try { parent = fs.realpathSync(path.dirname(item.path)); } catch { return GONE; }
  if (parent !== path.dirname(item.path)) return 'Its folder is a link to somewhere else.';
  const was = item.identity, is = identity(st);
  if (!was || was.dev !== is.dev || was.ino !== is.ino || was.dir !== is.dir) return CHANGED;
  // Logs and caches are written all the time; a personal file that changed must be looked at again.
  if (item.mode === 'trash' && !is.dir && (was.size !== is.size || was.mtime !== is.mtime)) return CHANGED;
  if (item.mode === 'trash' && is.dir && item.path.startsWith(`${home}/Library/`) && vault(item.path)) return PRIVATE;
  return null;
}

/** deps: synced() -> Promise<[folders iCloud keeps in step]>, openApps() -> Promise<Set of running app names in lower case | null>, home (canonical), trash(path) -> Promise, confirm({message, detail, button}) -> Promise<bool>,
 * send(channel, data), log(what, bytes), thumb(path) -> Promise<Uint8Array|null>,
 * spawn(section, opts) -> Worker-like (tests), acts: { section: module }, act deps. */
function create({ home, trash, confirm, send = () => {}, log = () => {}, thumb = async () => null, openApps = async () => null, synced = async () => [], spawn, acts = {}, actDeps = {} }) {
  const items = new Map();   // id -> { section, ...item, identity }
  const running = new Map(); // section -> { worker, stop }
  let counter = 0, busy = false, idle = Promise.resolve(); // idle: settles when the current removal is over
  const start = spawn || ((section, opts) => new Worker(path.join(__dirname, 'worker.js'), { workerData: { section, opts, home } }));

  /** What the scan found, with each file's identity as it is now. Called the moment the scan answers: an edit made
   * while the result waits to be listed must count as a change. */
  function seen(section, result) {
    return { limits: result.limits || [], data: result.data || null, groups: (result.groups || []).map((g) => ({ ...g, items: g.items.map((raw) => {
      const it = { ...raw, section, bytes: raw.bytes || 0 };
      if (!it.path || it.blocked != null) return it;
      let st;
      try { st = fs.lstatSync(it.path); } catch { it.blocked = GONE; return it; }
      it.blocked = policy.check(it.path, it.mode, home, st.isDirectory()) || (st.isSymbolicLink() ? 'It is a link, not the item itself.' : null);
      it.identity = identity(st);
      if (!it.bytes) it.bytes = st.isDirectory() ? 0 : used(st);
      return it;
    }) })) };
  }
  /** Lists a scan's items in place of the section's older ones. */
  function adopt(section, result, icloud) {
    for (const [id, it] of items) if (it.section === section) items.delete(id);
    for (const g of result.groups) g.items = g.items.map((it) => {
      it.id = `i${++counter}`;
      if (it.path && it.blocked == null) {
        if (it.mode === 'trash' && cloud.inside(it.path, icloud)) it.blocked = cloud.WHY;
        else if (!fs.existsSync(it.path)) it.blocked = GONE; // removed while the result waited
      }
      it.selected = it.blocked == null && it.selected === true;
      items.set(it.id, it);
      const { identity: _hidden, ...pub } = it;
      return pub;
    });
    return { section, ...result, time: Date.now() };
  }

  function scan(section, opts = {}) {
    cancel(section);
    return new Promise((resolve) => {
      let worker, answered = false;
      const end = (value) => { if (running.get(section) === entry) running.delete(section); resolve(value); };
      const entry = { stop: () => { end({ section, stopped: true }); worker.terminate(); } };
      running.set(section, entry);
      worker = start(section, opts);
      worker.on('message', async (m) => {
        if (running.get(section) !== entry) return;
        if (m.result) answered = true;
        if (m.progress) send('care:progress', { section, ...m.progress });
        else if (m.thumb) { const value = await thumb(m.thumb).catch(() => null); if (running.get(section) === entry) worker.postMessage({ reply: m.id, value }); }
        else if (m.error) end({ section, error: m.error });
        else if (m.result) {
          const found = seen(section, m.result), icloud = await synced();
          while (busy) await idle; // a removal under way must keep the items, and the sets of copies, it was confirmed for
          if (running.get(section) === entry) end(adopt(section, found, icloud));
        }
      });
      worker.on('error', (e) => end({ section, error: e.message }));
      worker.on('exit', () => { if (!answered) end({ section, error: 'The scan ended early.' }); });
    });
  }
  function cancel(section) { const r = running.get(section); if (r) r.stop(); }

  /** Removes the chosen items after a confirm. -> { ok, removed:[ids], bytes, failed:[{id,name,why}] } */
  async function remove(ids) {
    if (busy) return { ok: false, error: 'Something is already being removed.' };
    if (!Array.isArray(ids)) return { ok: false, error: 'Nothing is selected.' };
    // One file can be listed in several groups: each path goes, and is counted, once. Outer folders go first.
    const byPath = new Map(), ticked = new Map(); // path -> item; path -> the sets it was ticked in
    for (const id of new Set(ids)) {
      const it = items.get(id);
      if (!it || !it.path || it.blocked != null) continue;
      if (!byPath.has(it.path)) { byPath.set(it.path, it); ticked.set(it.path, new Set()); }
      if (it.set) ticked.get(it.path).add(it.set);
    }
    /** The chosen path that takes `p` with it: itself or a folder around it. The outermost one, or null. */
    const taker = (p) => { let hit = null; for (let q = p; ; q = path.dirname(q)) { if (byPath.has(q)) hit = q; if (q === path.dirname(q)) return hit; } };
    // An app goes before its data, so that its data can stay when macOS refuses the app.
    const isApp = (it) => it.kind === 'App' && !!it.meta;
    const chosen = [...byPath.values()].filter((it) => taker(it.path) === it.path).sort((x, y) => isApp(y) - isApp(x));
    if (!chosen.length) return { ok: false, error: 'Nothing is selected.' };
    let over; busy = true; idle = new Promise((res) => { over = res; });
    try {
      const forGood = chosen.filter((i) => i.mode === 'delete'), toTrash = chosen.filter((i) => i.mode === 'trash');
      const sum = (l) => human(l.reduce((n, i) => n + i.bytes, 0));
      const count = (l) => `${l.length} ${l.length === 1 ? 'item' : 'items'} (${sum(l)})`;
      const detail = [forGood.length && `${count(forGood)} will be deleted for good. This cannot be undone.`,
        toTrash.length && `${count(toTrash)} will move to the Trash, where you can put them back.`,
        forGood.some((i) => i.kind === 'cookies') && 'Deleting cookies signs you out of websites.'].filter(Boolean).join('\n');
      if (!(await confirm({ message: `Remove ${count(chosen)}?`, detail, button: 'Remove' }))) return { ok: false, error: null };
      const removed = [], failed = [], kept = new Set(), icloud = await synced();
      const plan = planned(chosen, taker, ticked);
      let bytes = 0, n = 0, gone = 0, apps = null, asked = -Infinity;
      for (const it of chosen) {
        send('care:progress', { section: it.section, text: it.name, fraction: n++ / chosen.length });
        let why = null;
        if (it.quit) { // its files are live while the app is open
          if (Date.now() - asked > 500) { apps = await openApps(); asked = Date.now(); }
          if (!apps || apps.has(it.quit.toLowerCase())) why = apps ? `Quit ${it.quit} first.` : `Memory Guard could not check whether ${it.quit} is open.`;
        }
        if (!why && !isApp(it) && it.meta && kept.has(it.meta.app)) why = 'The app was not removed, so its data was kept.';
        if (!why && it.mode === 'trash' && cloud.inside(it.path, icloud)) why = cloud.WHY;
        if (!why) why = recheck(it, home) || lastCopy(it, plan.get(it.path));
        if (!why) {
          try {
            if (it.mode === 'delete') await fs.promises.rm(it.path, { recursive: true, force: false, maxRetries: 1 });
            else await trash(it.path);
          } catch (e) { why = e.why ? e.why : /EPERM|EACCES|permission|not allowed/i.test(`${e.code} ${e.message}`) ? 'macOS did not allow it.' : 'It could not be removed.'; }
        }
        if (why && why !== GONE) { failed.push({ id: it.id, name: it.name, why }); if (isApp(it)) kept.add(it.meta.app); }
        else {
          if (!why) { bytes += it.bytes; gone++; }
          for (const id of plan.get(it.path).ids) { removed.push(id); items.delete(id); } // also where it is listed again
        }
      }
      if (gone) log(`Removed ${gone} ${gone === 1 ? 'item' : 'items'}.`, bytes);
      return { ok: true, removed, bytes, failed };
    } finally { busy = false; over(); }
  }
  /** One pass over everything listed: chosen path -> { ids: what leaves the lists with it, sets: for each set of copies
   * it takes from, the members nothing chosen takes }. A duplicate counts wherever its path was ticked (another
   * group or section, or a folder around it); a set of similar photos (p1, p2, …) only through its own list. */
  function planned(chosen, taker, ticked) {
    const plan = new Map(chosen.map((it) => [it.path, { ids: [], sets: new Map() }])), free = new Map();
    for (const [id, o] of items) {
      if (!o.path) continue;
      const by = taker(o.path);
      if (by) plan.get(by).ids.push(id);
      if (!o.set) continue;
      if (!free.has(o.set)) free.set(o.set, []);
      if (!by) free.get(o.set).push(o);
      else if (!/^p\d+$/.test(o.set) || (ticked.has(o.path) && ticked.get(o.path).has(o.set))) plan.get(by).sets.set(o.set, free.get(o.set));
    }
    return plan;
  }
  /** Why removing `it` would take the last copy of something, or null. */
  function lastCopy(it, { sets }) {
    for (const others of sets.values()) if (!others.some(survives)) return it.set ? 'It is the last copy, so it was kept.' : 'It is, or holds, the last copy of a duplicate file, so it was kept.';
    return null;
  }
  const survives = (o) => {
    try { const s = identity(fs.lstatSync(o.path)); const w = o.identity; return !!w && w.ino === s.ino && w.dev === s.dev && w.size === s.size && w.mtime === s.mtime; } catch { return false; }
  };

  /** A section's own action (acts[section][name]); only names the module exports can run. */
  async function act(section, name, arg) {
    const mod = Object.hasOwn(acts, section) ? acts[section] : null;
    if (!mod || !Object.hasOwn(mod, name) || typeof mod[name] !== 'function') return { ok: false, error: 'Unknown action.' };
    try { return await mod[name](arg, { ...actDeps, home, confirm, item: (id) => items.get(id) || null }); }
    catch (e) { return { ok: false, error: e.message }; }
  }

  return { scan, cancel, remove, act, item: (id) => items.get(id) || null };
}

module.exports = { create, recheck, identity, human };
