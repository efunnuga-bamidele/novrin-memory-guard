'use strict';
// The care window: the sidebar, each section's start page, the scan, the result tiles, the manager and the
// end page. A section file calls Care.define(def):
//   id, nav, title, tagline, features: [label], verb: 'Looking for junk…'
//   opts(): scan options                     summary(result): { headline, sub }
//   tiles(result): [{ title, sub, groups: [ids], button?, onClick?(api), wide? }]
//   smart(result): { value, sub, ids: [item ids Smart Care may remove] } | null
//   render(host, result, api): draws its own results instead of tiles
//   start(host, api): adds controls under the features on the start page
// api: { el, R, result(), ticked(): Set, setTicked(Set), remove(ids), act(name, arg), review(groupIds), rescan(), toast(text) }
window.Care = (() => {
  const R = window.careRules, defs = new Map(), S = new Map();
  const ORDER = ['smart', 'cleanup', 'protection', 'performance', 'apps', 'clutter', 'lens', 'memory'];
  const SMART = ['cleanup', 'protection', 'performance', 'apps', 'clutter'];
  const byId = (id) => document.getElementById(id);
  const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
  const button = (cls, text, fn) => { const b = el('button', cls, text); b.type = 'button'; b.onclick = fn; return b; };
  const emblem = (id, cls) => { const d = el('div', cls); d.innerHTML = window.emblems.markup(id); return d; }; // fixed markup
  const calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
  let current = null, manager = null;

  const state = (id) => { if (!S.has(id)) S.set(id, { phase: 'idle', result: null, ticked: new Set(), progress: null, removing: false, done: null }); return S.get(id); };
  const api = (id) => ({ el, button, R, emblem,
    result: () => state(id).result, ticked: () => state(id).ticked, setTicked: (s) => { state(id).ticked = s; },
    remove: (ids) => remove(id, ids), act: (name, arg) => window.care.act(id, name, arg), review: (groups) => review(id, groups),
    rescan: () => scan(id), toast, refresh: () => { if (current === id) draw(); } });

  function define(def) { defs.set(def.id, def); }

  // --- the sidebar ---------------------------------------------------------------------------------
  function sidebar() {
    const nav = byId('side'); nav.replaceChildren();
    for (const id of ORDER) {
      const def = defs.get(id); if (!def) continue;
      const b = button('nav', null, () => open(id)); b.dataset.id = id; b.title = def.nav;
      b.append(emblem(id, 'nav-em'), el('span', 'nav-label', def.nav), el('span', 'nav-badge'));
      nav.append(b);
    }
  }
  function marks() {
    for (const b of byId('side').children) {
      const s = state(b.dataset.id), on = b.dataset.id === current;
      b.classList.toggle('on', on); if (on) b.setAttribute('aria-current', 'page'); else b.removeAttribute('aria-current');
      b.classList.toggle('busy', s.phase === 'scan'); b.classList.toggle('ready', s.phase === 'results' && !on);
    }
  }
  function open(id) {
    if (id === current && !manager) return;
    closeManager();
    const from = current; current = id;
    document.body.dataset.section = id;
    marks();
    const stage = byId('stage');
    if (!from || calm()) { draw(); return; }
    stage.classList.add('leaving');                       // blurs out, then the next page sharpens in
    clearTimeout(open.t); open.t = setTimeout(() => { stage.classList.remove('leaving'); draw(); }, 200);
  }

  // --- pages ------------------------------------------------------------------------------------------
  function draw() {
    const def = defs.get(current), s = state(current), stage = byId('stage');
    const memory = current === 'memory';
    byId('memoryPage').hidden = !memory; stage.hidden = memory;
    document.body.classList.toggle('compact', memory || s.phase !== 'idle' || !!manager);
    const go = byId('go'); go.hidden = memory || !!manager;
    byId('again').hidden = memory || s.phase === 'idle' || s.phase === 'scan' || !!manager;
    byId('crumb').textContent = s.phase === 'idle' && !memory ? '' : def.nav;
    marks();
    if (memory) return;
    stage.dataset.phase = s.phase;
    stage.classList.toggle('norun', s.phase === 'results' && !!def.noRun);
    stage.replaceChildren({ idle: idlePage, scan: scanPage, results: resultsPage, done: donePage }[s.phase](def, s));
    goButton(def, s);
  }
  function idlePage(def, s) {
    const p = el('div', 'idle'); const t = el('div', 'intro');
    t.append(el('h1', null, def.title), el('p', 'tagline', def.tagline));
    const ul = el('ul', 'features');
    for (const f of def.features) { const li = el('li'); li.append(el('i', 'bullet'), el('span', null, f)); ul.append(li); }
    t.append(ul);
    if (def.start) def.start(t, api(def.id));
    if (s.error) t.append(el('p', 'fail', s.error));
    p.append(emblem(def.id, 'emblem'), t);
    [...t.children].forEach((c, i) => c.style.setProperty('--i', i + 1));
    return p;
  }
  function scanPage(def, s) {
    const p = el('div', 'scan');
    const line = el('h1', 'verb', s.verb || def.verb); const where = el('p', 'where', (s.progress && s.progress.text) || '');
    where.id = 'where'; line.id = 'verb';
    p.append(emblem(s.showing || def.id, 'emblem tilt'), line, where);
    return p;
  }
  function tileEl(t, i, id) {
    const b = el('section', `card${t.wide ? ' wide' : ''}`); b.style.setProperty('--i', i);
    b.append(emblem(t.emblem || id, 'card-em'), el('h2', null, t.title), el('p', null, t.sub || ''));
    const row = el('div', 'card-row');
    if (t.check) row.append(t.check);
    if (t.onClick || t.groups) row.append(button('chip-btn', t.button || 'Review', () => (t.onClick ? t.onClick(api(id)) : review(id, t.groups))));
    b.append(row);
    return b;
  }
  function limits(host, result) {
    if (!result.limits || !result.limits.length) return;
    const d = el('details', 'limits'); d.append(el('summary', null, `${R.plural(result.limits.length, 'area')} could not be fully checked`));
    for (const l of result.limits) d.append(el('p', null, l));
    if (result.limits.some((l) => /Full Disk Access/.test(l))) d.append(button('chip-btn', 'Open Privacy settings', () => window.care.openPrivacy('disk')));
    host.append(d);
  }
  function resultsPage(def, s) {
    const p = el('div', 'results');
    if (def.id === 'smart') { smartResults(p, s); return p; }
    const sum = def.summary(s.result);
    const head = el('header', 'head'); head.append(el('h1', null, sum.headline), el('p', null, sum.sub || '')); p.append(head);
    if (def.render) { const host = el('div', 'custom'); p.append(host); def.render(host, s.result, api(def.id)); }
    else { const g = el('div', 'cards'); def.tiles(s.result).forEach((t, i) => g.append(tileEl(t, i, def.id))); p.append(g); }
    limits(p, s.result);
    return p;
  }
  function donePage(def, s) {
    const p = el('div', 'finish'); const d = s.done;
    const ring = el('div', 'burst'); ring.append(emblem(def.id, 'emblem')); for (let i = 0; i < 14; i++) { const k = el('i'); k.style.setProperty('--i', i); ring.append(k); }
    const num = el('h1', null, ''); count(num, d.bytes);
    p.append(ring, num, el('p', 'tagline', d.trashed ? 'removed. Items in the Trash take up space until you empty it.' : 'cleaned up'));
    if (d.failed.length) {
      const f = el('details', 'limits'); f.append(el('summary', null, `${R.plural(d.failed.length, 'item')} could not be removed`));
      for (const x of d.failed.slice(0, 50)) f.append(el('p', null, `${x.name}: ${x.why}`));
      p.append(f);
    }
    return p;
  }
  function count(node, to) {
    if (calm() || !to) { node.textContent = R.human(to); return; }
    const t0 = performance.now(), ms = 900;
    const step = (t) => { const k = Math.min(1, (t - t0) / ms); node.textContent = R.human(to * (1 - (1 - k) ** 3)); if (k < 1) requestAnimationFrame(step); };
    requestAnimationFrame(step);
  }

  // --- the round button ----------------------------------------------------------------------------------
  function goButton(def, s) {
    const go = byId('go'), b = byId('goBtn');
    const ids = s.phase === 'results' ? selected(def, s) : [];
    const what = s.removing ? 'Cleaning' : s.phase === 'scan' ? 'Stop' : s.phase === 'results' && !def.noRun ? 'Clean' : s.phase === 'done' ? 'Done' : 'Scan';
    b.textContent = what; b.disabled = s.removing || (what === 'Clean' && !ids.length);
    go.classList.toggle('running', s.phase === 'scan' || s.removing);
    go.hidden = go.hidden || (s.phase === 'results' && !!def.noRun);
    ring(s.progress && s.progress.fraction);
    b.onclick = () => {
      if (what === 'Scan') scan(def.id); else if (what === 'Stop') stop(def.id);
      else if (what === 'Clean') remove(def.id, ids); else if (what === 'Done') { s.phase = 'idle'; s.result = null; draw(); }
    };
  }
  function ring(f) { const c = byId('goRing'); c.classList.toggle('unknown', f == null); c.style.strokeDashoffset = f == null ? 0.72 : 1 - Math.max(0.02, Math.min(1, f)); }
  const selected = (def, s) => (def.id === 'smart' ? smartIds(s) : [...s.ticked]);

  /** Asks the main process; a call that fails is an answer too, so no page waits for ever. */
  const ask = async (fn) => { try { return await fn(); } catch (e) { return { ok: false, error: e.message }; } };
  // --- scanning ----------------------------------------------------------------------------------------
  function scan(id) { const s = state(id); if (s.phase === 'scan' || s.removing) return; s.wait = run(id); }
  async function run(id) {
    const def = defs.get(id), s = state(id);
    const run = s.run = {}; Object.assign(s, { phase: 'scan', progress: null, error: null, result: null, ticked: new Set(), verb: null, showing: null });
    closeManager(); if (current === id) draw(); else marks();
    if (id === 'smart') { await smartScan(s, run); return; }
    const t0 = performance.now();
    const r = await ask(() => window.care.scan(id, def.opts ? def.opts() : {}));
    if (!calm()) await new Promise((k) => setTimeout(k, Math.max(0, 1400 - (performance.now() - t0)))); // the page has time to settle in
    if (s.run !== run) return;
    take(id, r);
    if (current === id) draw(); else marks();
  }
  function take(id, r) {
    const s = state(id);
    if (manager && manager.id === id) closeManager(); // its list belongs to the older result
    if (r.stopped || r.error) { s.phase = 'idle'; s.error = r.error ? `The scan could not finish. ${r.error}` : null; s.result = null; s.ticked = new Set(); return false; }
    s.result = r; s.ticked = R.defaults(r); s.phase = 'results'; return true;
  }
  function stop(id) {
    const s = state(id); s.run = null; s.phase = 'idle';
    // Smart Care stops only the scan it started, never one the person started in a section.
    if (id !== 'smart') window.care.cancel(id); else if (s.showing && state(s.showing).phase !== 'scan') window.care.cancel(s.showing);
    draw();
  }
  window.care.onProgress((p) => {
    for (const id of [p.section, 'smart']) {
      const s = state(id);
      if (s.phase !== 'scan' && !s.removing) continue;
      if (id === 'smart' && p.section !== s.showing && !s.removing) continue;
      s.progress = id === 'smart' && !s.removing ? { text: p.text, fraction: (s.step + (p.fraction || 0)) / SMART.length } : p;
      if (current === id) { const w = byId('where'); if (w) w.textContent = p.text; ring(s.progress.fraction); }
    }
  });

  // --- Smart Care: every section in turn, then one tile for each ------------------------------------------
  async function smartScan(s, run) {
    s.parts = {};
    const parts = SMART.filter((id) => defs.has(id));
    for (let i = 0; i < parts.length; i++) {
      const id = parts[i];
      Object.assign(s, { step: i, showing: id, verb: defs.get(id).verb, progress: { text: '', fraction: i / parts.length } });
      if (current === 'smart') draw();
      let [r] = await Promise.all([part(id), new Promise((k) => setTimeout(k, calm() ? 0 : 1100))]);
      if (s.run !== run) return;
      if (state(id).phase === 'scan') { r = await own(id); if (s.run !== run) return; } // started while this step was still on show
      s.parts[id] = r;
      if (!r.own) take(id, r);
    }
    Object.assign(s, { phase: 'results', result: { groups: [], limits: [] }, off: new Set(), showing: null });
    if (current === 'smart') draw(); else marks();
  }
  /** One section's answer for Smart Care. A scan the person started there is waited for and used, not cut short. */
  async function own(id) { const s = state(id); while (s.phase === 'scan') await s.wait; return { own: true, limits: [], groups: [], ...(s.result || { stopped: true }) }; }
  async function part(id) {
    const s = state(id);
    if (s.phase === 'scan') return own(id);
    const r = await ask(() => window.care.scan(id, { smart: true }));
    return s.phase === 'scan' ? own(id) : r;
  }
  const smartPart = (id) => { const s = state(id), def = defs.get(id); return s.result && def.smart ? def.smart(s.result, s.ticked) : null; };
  const smartIds = (s) => SMART.filter((id) => !s.off.has(id)).flatMap((id) => { const x = smartPart(id); return x ? x.ids : []; });
  function smartResults(p, s) {
    const parts = SMART.filter((id) => defs.has(id)), now = (id) => state(id).result;
    const found = parts.reduce((k, id) => k + (now(id) && defs.get(id).smart ? defs.get(id).smart(now(id), R.defaults(now(id))).ids.length : 0), 0);
    const say = R.verdict(parts.map(now), smartIds(s).length, found);
    const head = el('header', 'head');
    head.append(el('h1', null, say.headline), el('p', null, say.sub));
    const g = el('div', 'cards smart');
    SMART.filter((id) => defs.has(id)).forEach((id, i) => {
      const x = smartPart(id), failed = s.parts && s.parts[id] && s.parts[id].error;
      const t = { title: x ? x.value : 'Not checked', sub: x ? x.sub : failed || '', emblem: id, wide: i > 2, button: 'Review', onClick: x ? () => open(id) : null };
      if (x && x.ids.length) {
        const c = el('input', 'tick'); c.type = 'checkbox'; c.checked = !s.off.has(id); c.setAttribute('aria-label', `Include ${defs.get(id).nav}`);
        c.onchange = () => { if (c.checked) s.off.delete(id); else s.off.add(id); goButton(defs.get('smart'), s); };
        t.check = c;
      }
      const card = tileEl(t, i, id); card.prepend(el('div', 'card-name', defs.get(id).nav)); g.append(card);
    });
    p.append(head, g);
  }

  // --- removing -----------------------------------------------------------------------------------------
  async function remove(id, ids) {
    const s = state(id);
    if (s.removing || !ids.length) return null;
    s.removing = true;
    if (manager) drawFooter(); else goButton(defs.get(id), s);
    const out = await ask(() => window.care.remove(ids));
    s.removing = false;
    if (!out.ok) { if (out.error) toast(out.error); if (manager) drawFooter(); else if (current === id) goButton(defs.get(id), s); return out; }
    const went = new Set(out.removed);
    const trashed = [...S.values()].flatMap((x) => R.itemsOf(x.result)).some((i) => went.has(i.id) && i.mode === 'trash');
    for (const [, x] of S) if (x.result) { x.result = R.without(x.result, out.removed); for (const r of out.removed) x.ticked.delete(r); }
    s.done = { ...out, trashed };
    if (manager && manager.id !== id) drawManager(); else closeManager();
    s.phase = out.removed.length ? 'done' : s.result ? 'results' : 'idle';
    if (!out.removed.length && out.failed.length) toast(`${out.failed[0].name}: ${out.failed[0].why}`);
    if (current === id) draw(); else marks();
    return out;
  }

  // --- the manager: areas, filters, files -----------------------------------------------------------------
  function review(id, groups) {
    const s = state(id); const all = s.result.groups;
    manager = { id, group: (groups && groups[0]) || (all[0] && all[0].id), query: '', sort: 'size', kind: null, only: false, shown: 200, back: document.activeElement };
    byId('manager').hidden = false; byId('managerTitle').textContent = defs.get(id).nav; byId('find').value = ''; byId('sort').value = 'size';
    draw(); drawManager(); requestAnimationFrame(() => byId('manager').classList.add('open')); byId('back').focus();
  }
  function closeManager() {
    if (!manager) return;
    const m = manager; manager = null; byId('manager').classList.remove('open'); byId('manager').hidden = true;
    if (current === m.id) draw();
  }
  function drawManager() {
    const m = manager, s = state(m.id), group = s.result.groups.find((g) => g.id === m.group) || { title: '', items: [] };
    const left = byId('areas'); left.replaceChildren();
    for (const g of s.result.groups) {
      const b = button(`area${g.id === m.group ? ' on' : ''}`, null, () => { Object.assign(m, { group: g.id, kind: null, only: false, shown: 200 }); drawManager(); });
      b.append(el('span', null, g.title), el('em', null, R.human(R.bytes(g.items)))); left.append(b);
    }
    const mid = byId('filters'); mid.replaceChildren(el('h2', null, group.title), el('p', null, group.note || ''));
    const filter = (label, on, value, set) => { const b = button(`area${on ? ' on' : ''}`, null, () => { set(); m.shown = 200; drawManager(); }); b.append(el('span', null, label), el('em', null, value)); mid.append(b); };
    const ticked = group.items.filter((i) => s.ticked.has(i.id));
    filter('All', !m.kind && !m.only, R.human(R.bytes(group.items)), () => { m.kind = null; m.only = false; });
    filter('Selected', m.only, R.human(R.bytes(ticked)), () => { m.kind = null; m.only = true; });
    for (const k of R.kinds(group.items)) filter(k, m.kind === k, R.human(R.bytes(group.items.filter((i) => i.kind === k))), () => { m.kind = k; m.only = false; });
    drawFiles(group); drawFooter();
  }
  function drawFiles(group) {
    const m = manager, s = state(m.id), box = byId('files'), items = R.list(group.items, { query: m.query, sort: m.sort, kind: m.kind, only: m.only ? s.ticked : null });
    const keep = box.scrollTop; box.replaceChildren();
    const can = items.filter(R.tickable);
    if (can.length) {
      const all = el('label', 'file all'); const c = el('input', 'tick'); c.type = 'checkbox';
      const target = R.tickAll(items, s.ticked, true); c.checked = [...target].every((x) => s.ticked.has(x)) && can.some((i) => s.ticked.has(i.id));
      c.onchange = () => { s.ticked = R.tickAll(items, s.ticked, c.checked); drawManager(); };
      all.append(c, el('span', null, can.some((i) => i.set) ? 'Select all but one copy of each' : 'Select all')); box.append(all);
    }
    if (!items.length) box.append(el('p', 'none', m.query ? 'Nothing matches.' : 'Nothing here.'));
    let last = null;
    for (const i of items.slice(0, m.shown)) {
      const row = el('label', `file${i.blocked != null ? ' blocked' : ''}${i.set && i.set !== last ? ' first' : ''}`); last = i.set;
      const c = el('input', 'tick'); c.type = 'checkbox'; c.checked = s.ticked.has(i.id); c.disabled = i.blocked != null;
      c.onchange = () => { if (c.checked) s.ticked.add(i.id); else s.ticked.delete(i.id); drawFooter(); };
      const what = el('span', 'file-what'); what.append(el('b', null, i.name), el('small', null, i.blocked || i.detail || R.place(i.path)));
      row.append(c, what);
      if (i.date) row.append(el('time', null, new Date(i.date).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' })));
      row.append(el('em', null, i.bytes ? R.human(i.bytes) : '–'));
      if (i.path) { const f = button('reveal', '⌕', (e) => { e.preventDefault(); window.care.reveal(i.id); }); f.title = 'Show in Finder'; f.setAttribute('aria-label', `Show ${i.name} in Finder`); row.append(f); }
      box.append(row);
    }
    if (items.length > m.shown) box.append(button('more', `Show more (${(items.length - m.shown).toLocaleString('en-US')} left)`, () => { m.shown += 400; drawFiles(group); }));
    box.scrollTop = keep;
  }
  function drawFooter() {
    const s = state(manager.id), items = R.itemsOf(s.result).filter((i) => s.ticked.has(i.id)), files = R.once(items);
    byId('picked').textContent = files.length ? `${R.plural(files.length, 'item')} selected · ${R.human(R.bytes(files))}` : 'No items selected';
    const b = byId('removeBtn'); b.disabled = !items.length || s.removing; b.textContent = s.removing ? 'Removing…' : 'Remove';
    b.onclick = () => remove(manager.id, items.map((i) => i.id));
  }
  byId('back').onclick = closeManager;
  byId('find').oninput = (e) => { manager.query = e.target.value; manager.shown = 200; drawManager(); };
  byId('sort').onchange = (e) => { manager.sort = e.target.value; drawManager(); };
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && manager) closeManager(); });
  byId('again').onclick = () => { const s = state(current); if (s.removing) return; s.phase = 'idle'; s.result = null; s.done = null; draw(); };

  function toast(text) { const t = byId('toast'); t.textContent = text; t.classList.add('on'); clearTimeout(toast.t); toast.t = setTimeout(() => t.classList.remove('on'), 5000); }

  function begin() {
    define({ id: 'memory', nav: 'Memory', title: 'Memory' });
    sidebar(); open('smart');
    window.care.onOpen((id) => { if (defs.has(id)) open(id); });
  }
  return { define, begin, open };
})();
Care.define({ id: 'smart', nav: 'Smart Care', title: 'Smart Care', tagline: 'One check of everything that keeps your Mac quick, tidy and safe.',
  features: ['Junk and leftovers', 'Browser traces and safety', 'Startup items and upkeep', 'Apps and duplicate downloads'], verb: 'Checking your Mac…' });
