'use strict';
// Scans and removals for the care sections, in the main process. The window only ever holds item ids: the
// paths, and the file identities seen at the scan, stay here and are checked again right before a removal.
const fs = require('fs');
const path = require('path');
const { Worker } = require('worker_threads');
const policy = require('./policy');
const { used } = require('./walk');

const GONE = 'It is no longer there.';
const CHANGED = 'It changed since the scan. Scan again.';

function human(n) {
  if (n >= 1e9) return `${(n / 1e9).toFixed(1)} GB`;
  if (n >= 1e6) return `${Math.round(n / 1e6)} MB`;
  return `${Math.max(n > 0 ? 1 : 0, Math.round(n / 1e3))} KB`;
}

const identity = (st) => ({ dev: st.dev, ino: st.ino, dir: st.isDirectory(), size: st.size, mtime: st.mtimeMs });
/** Why the thing at item.path may not be removed now, or null. */
function recheck(item, home) {
  const no = policy.check(item.path, item.mode, home);
  if (no) return no;
  let st;
  try { st = fs.lstatSync(item.path); } catch (e) { return e.code === 'ENOENT' ? GONE : 'Memory Guard is not allowed to open it.'; }
  if (st.isSymbolicLink()) return 'It is a link, not the item itself.';
  let parent;
  try { parent = fs.realpathSync(path.dirname(item.path)); } catch { return GONE; }
  if (parent !== path.dirname(item.path)) return 'Its folder is a link to somewhere else.';
  const was = item.identity, is = identity(st);
  if (!was || was.dev !== is.dev || was.ino !== is.ino || was.dir !== is.dir) return CHANGED;
  // Logs and caches are written all the time; a personal file that changed must be looked at again.
  if (item.mode === 'trash' && !is.dir && (was.size !== is.size || was.mtime !== is.mtime)) return CHANGED;
  return null;
}

/** deps: openApps() -> Promise<Set of running app names in lower case | null>, home (canonical), trash(path) -> Promise, confirm({message, detail, button}) -> Promise<bool>,
 * send(channel, data), log(what, bytes), thumb(path) -> Promise<Uint8Array|null>,
 * spawn(section, opts) -> Worker-like (tests), acts: { section: module }, act deps. */
function create({ home, trash, confirm, send = () => {}, log = () => {}, thumb = async () => null, openApps = async () => null, spawn, acts = {}, actDeps = {} }) {
  const items = new Map();   // id -> { section, ...item, identity }
  const running = new Map(); // section -> { worker, stop }
  let counter = 0, busy = false;
  const start = spawn || ((section, opts) => new Worker(path.join(__dirname, 'worker.js'), { workerData: { section, opts, home } }));

  function adopt(section, result) {
    for (const [id, it] of items) if (it.section === section) items.delete(id);
    const groups = (result.groups || []).map((g) => ({ ...g, items: g.items.map((raw) => {
      const it = { ...raw, id: `i${++counter}`, section, bytes: raw.bytes || 0 };
      if (it.path && it.blocked == null) {
        it.blocked = policy.check(it.path, it.mode, home);
        if (it.blocked == null) {
          try {
            const st = fs.lstatSync(it.path);
            if (st.isSymbolicLink()) it.blocked = 'It is a link, not the item itself.';
            it.identity = identity(st);
            if (!it.bytes) it.bytes = st.isDirectory() ? 0 : used(st);
          } catch { it.blocked = GONE; }
        }
      }
      it.selected = it.blocked == null && raw.selected === true;
      items.set(it.id, it);
      const { identity: _hidden, ...pub } = it;
      return pub;
    }) }));
    return { section, groups, limits: result.limits || [], data: result.data || null, time: Date.now() };
  }

  function scan(section, opts = {}) {
    cancel(section);
    return new Promise((resolve) => {
      let worker;
      const end = (value) => { if (running.get(section) === entry) running.delete(section); resolve(value); };
      const entry = { stop: () => { end({ section, stopped: true }); worker.terminate(); } };
      running.set(section, entry);
      worker = start(section, opts);
      worker.on('message', async (m) => {
        if (running.get(section) !== entry) return;
        if (m.progress) send('care:progress', { section, ...m.progress });
        else if (m.thumb) { const value = await thumb(m.thumb).catch(() => null); if (running.get(section) === entry) worker.postMessage({ reply: m.id, value }); }
        else if (m.error) end({ section, error: m.error });
        else if (m.result) end(adopt(section, m.result));
      });
      worker.on('error', (e) => end({ section, error: e.message }));
      worker.on('exit', () => end({ section, error: 'The scan ended early.' }));
    });
  }
  function cancel(section) { const r = running.get(section); if (r) r.stop(); }

  /** Removes the chosen items after a confirm. -> { ok, removed:[ids], bytes, failed:[{id,name,why}] } */
  async function remove(ids) {
    if (busy) return { ok: false, error: 'Something is already being removed.' };
    if (!Array.isArray(ids)) return { ok: false, error: 'Nothing is selected.' };
    // One file can be listed in several groups: each path goes, and is counted, once. Outer folders go first.
    const byPath = new Map();
    for (const id of new Set(ids)) { const it = items.get(id); if (it && it.path && it.blocked == null && (!byPath.has(it.path) || it.set)) byPath.set(it.path, it); }
    const chosen = [...byPath.values()].filter((it) => ![...byPath.keys()].some((p) => it.path.startsWith(`${p}/`)));
    if (!chosen.length) return { ok: false, error: 'Nothing is selected.' };
    busy = true;
    try {
      const forGood = chosen.filter((i) => i.mode === 'delete'), toTrash = chosen.filter((i) => i.mode === 'trash');
      const sum = (l) => human(l.reduce((n, i) => n + i.bytes, 0));
      const count = (l) => `${l.length} ${l.length === 1 ? 'item' : 'items'} (${sum(l)})`;
      const detail = [forGood.length && `${count(forGood)} will be deleted for good. This cannot be undone.`,
        toTrash.length && `${count(toTrash)} will move to the Trash, where you can put them back.`,
        forGood.some((i) => i.kind === 'cookies') && 'Deleting cookies signs you out of websites.'].filter(Boolean).join('\n');
      if (!(await confirm({ message: `Remove ${count(chosen)}?`, detail, button: 'Remove' }))) return { ok: false, error: null };
      const removed = [], failed = [];
      let bytes = 0, n = 0, gone = 0;
      for (const it of chosen) {
        send('care:progress', { section: it.section, text: it.name, fraction: n++ / chosen.length });
        let why = recheck(it, home);
        if (!why && it.quit) { // its files are live while the app is open; asked again for each item, as late as possible
          const open = await openApps();
          if (!open || open.has(it.quit.toLowerCase())) why = open ? `Quit ${it.quit} first.` : `Memory Guard could not check whether ${it.quit} is open.`;
        }
        if (!why) why = lastCopy(it, chosen);
        if (!why) {
          try {
            if (it.mode === 'delete') await fs.promises.rm(it.path, { recursive: true, force: false, maxRetries: 1 });
            else await trash(it.path);
          } catch (e) { why = /EPERM|EACCES|permission|not allowed/i.test(`${e.code} ${e.message}`) ? 'macOS did not allow it.' : 'It could not be removed.'; }
        }
        if (why && why !== GONE) failed.push({ id: it.id, name: it.name, why });
        else {
          if (!why) { bytes += it.bytes; gone++; }
          for (const [id, o] of items) if (o.path && covers(it, o)) { removed.push(id); items.delete(id); } // also where it is listed again
        }
      }
      if (gone) log(`Removed ${gone} ${gone === 1 ? 'item' : 'items'}.`, bytes);
      return { ok: true, removed, bytes, failed };
    } finally { busy = false; }
  }
  const covers = (outer, o) => o.path === outer.path || o.path.startsWith(`${outer.path}/`);
  /** Why removing `it` would take the last copy of something, or null. A duplicate counts wherever its path was
   * ticked (another group, or a folder around it); a set of similar photos only through its own list. */
  function lastCopy(it, chosen) {
    const sets = new Set(it.set ? [it.set] : []);
    const same = [...items.values()].filter((o) => o.set && o.path && o.section === it.section);
    for (const o of same) if (!/^p\d+$/.test(o.set) && covers(it, o)) sets.add(o.set);
    for (const set of sets) {
      if (!same.some((o) => o.set === set && !chosen.some((c) => covers(c, o)) && survives(o))) {
        return it.set ? 'It is the last copy, so it was kept.' : 'It holds the last copy of a duplicate file, so it was kept.';
      }
    }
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
