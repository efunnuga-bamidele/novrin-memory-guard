'use strict';
// Applications: three tiles, a list of apps to uninstall with their data, and the updates found.
(() => {
  const CSS = `.apps-pane{width:100%;max-width:860px;margin:0 auto;background:#fbfafd;color:#1d1930;border-radius:16px;padding:14px;text-align:left}
.apps-pane button{color:inherit}.apps-pane .chip-btn{background:#efeaf7;border-color:#ddd6ea}.apps-pane .chip-btn:hover{background:#e4dcf1}
.apps-pane .chip-btn.main{background:var(--a);border-color:var(--a);color:#fff}
.apps-bar{display:flex;align-items:center;gap:10px;padding:0 0 10px}.apps-bar h2{flex:1;font-size:15px;margin:0}
.apps-bar input,.apps-bar select{height:30px;border:1px solid #ddd6ea;border-radius:8px;padding:0 9px;background:#fff;color:#1d1930;font:inherit;font-size:13px}
.apps-note{font-size:12px;line-height:1.45;color:#6d6680;margin:0 0 10px}
.apps-row{display:flex;align-items:center;gap:8px}.apps-row .file{flex:1;min-width:0}.apps-data .file{min-height:40px;margin-left:30px}
.apps-foot{position:sticky;bottom:0;display:flex;align-items:center;justify-content:space-between;gap:12px;padding:12px 0 16px;margin-top:8px;z-index:1;border-top:1px solid #e9e5f1;background:#fbfafd;font-size:13px;font-weight:600}
.apps-pane :focus-visible{outline-color:var(--a)}`;
  const SORT = { size: (a, b) => b.bytes - a.bytes, name: (a, b) => a.app.name.localeCompare(b.app.name), used: (a, b) => (a.info.lastUsed || 0) - (b.info.lastUsed || 0) };
  const PROMISE = 'Memory Guard only looks. It never downloads or installs an update; you update from the app, the App Store or Homebrew.';
  // What this section shows belongs to one scan; a new scan starts at the tiles again.
  let v = { time: null };
  const fresh = (result) => { if (v.time !== result.time) v = { time: result.time, view: 'tiles', query: '', sort: 'size', open: new Set(), busy: false, out: null }; };

  const group = (result, id) => ((result && result.groups) || []).find((g) => g.id === id) || { items: [] };
  /** The apps of a result, each with its data: [{ app, data, info, bytes }]. */
  function appsOf(result) {
    const items = group(result, 'uninstall').items, info = new Map(((result && result.data && result.data.apps) || []).map((a) => [a.path, a]));
    const data = new Map();
    for (const i of items) if (i.kind === 'App data') { const k = i.meta.app; if (!data.has(k)) data.set(k, []); data.get(k).push(i); }
    return items.filter((i) => i.kind === 'App').map((app) => {
      const own = data.get(app.meta.app) || [];
      return { app, data: own, info: info.get(app.path) || {}, bytes: [app, ...own].reduce((n, i) => n + (i.bytes || 0), 0) };
    });
  }
  const day = (t) => new Date(t).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' });

  function tiles(host, result, api) {
    const { el, R } = api, apps = appsOf(result), left = group(result, 'leftovers').items;
    const cards = el('div', 'cards');
    const card = (title, sub, label, fn) => {
      const c = el('section', 'card'), row = el('div', 'card-row');
      c.append(api.emblem('apps', 'card-em'), el('h2', null, title), el('p', null, sub));
      if (label) row.append(api.button('chip-btn', label, fn));
      c.append(row); c.style.setProperty('--i', cards.children.length); cards.append(c);
    };
    const go = (view) => () => { v.view = view; api.refresh(); };
    card('Uninstall apps', apps.length ? `${R.plural(apps.length, 'app')}, ${R.human(apps.reduce((n, a) => n + a.bytes, 0))} with their data` : 'No apps to list', apps.length && 'Choose apps', go('uninstall'));
    card('Leftovers', left.length ? `${R.plural(left.length, 'item')} from deleted apps, ${R.human(R.bytes(left))}`
      : result.limits && result.limits.length ? 'None found in the areas that could be checked' : 'None found', left.length && 'Review', () => api.review(['leftovers']));
    const u = v.out;
    card('Updates', v.busy ? 'Checking…' : u ? (u.updates.length ? `${R.plural(u.updates.length, 'app')} can be updated` : u.checked ? 'No newer versions found' : 'None of your apps could be checked') : 'Asks each app’s update address, the App Store and Homebrew',
      v.busy || u ? 'Show' : 'Check for updates', v.busy || u ? go('updates') : () => check(api));
    host.append(cards);
  }

  function pane(host, api, title, ...tools) {
    const p = api.el('div', 'apps-pane'), bar = api.el('div', 'apps-bar');
    bar.append(api.button('chip-btn', 'Back', () => { v.view = 'tiles'; api.refresh(); }), api.el('h2', null, title), ...tools);
    p.append(bar); host.append(p);
    return p;
  }

  function uninstall(host, result, api) {
    const { el, R } = api, all = appsOf(result), ours = new Set(all.flatMap((a) => [a.app, ...a.data]).map((i) => i.id));
    const find = el('input'); find.type = 'search'; find.placeholder = 'Search'; find.value = v.query; find.setAttribute('aria-label', 'Search apps');
    const sort = el('select'); sort.setAttribute('aria-label', 'Sort by');
    for (const [k, label] of [['size', 'Size'], ['name', 'Name'], ['used', 'Longest unused']]) { const o = el('option', null, label); o.value = k; sort.append(o); }
    sort.value = v.sort;
    const p = pane(host, api, 'Uninstall apps', find, sort);
    p.append(el('p', 'apps-note', 'Ticking an app also ticks its settings and data. Untick anything you want to keep. Everything goes to the Trash.'));
    const list = el('div'), foot = el('div', 'apps-foot'); p.append(list, foot);
    const picked = () => [...api.ticked()].filter((id) => ours.has(id));
    const tick = (items, on) => { const s = new Set(api.ticked()); for (const i of items) if (on && R.tickable(i)) s.add(i.id); else s.delete(i.id); api.setTicked(s); draw(); const b = boxes.get(items[0].id); if (b) b.focus(); };
    const boxes = new Map(); // drawing again replaces the checkboxes, so the keyboard goes back to the same one

    function row(i, name, note, bytes, onTick) {
      const f = el('label', `file${R.tickable(i) ? '' : ' blocked'}`), c = el('input', 'tick'), what = el('span', 'file-what');
      c.type = 'checkbox'; c.checked = api.ticked().has(i.id); c.disabled = !R.tickable(i); c.onchange = () => onTick(c.checked); boxes.set(i.id, c);
      what.append(el('b', null, name), el('small', null, i.blocked || note)); f.append(c, what, el('em', null, R.human(bytes)));
      return f;
    }
    function draw() {
      boxes.clear(); list.replaceChildren(); foot.replaceChildren();
      const q = v.query.trim().toLowerCase(), shown = all.filter((a) => a.app.name.toLowerCase().includes(q)).sort(SORT[v.sort]);
      if (!shown.length) list.append(el('p', 'none', q ? 'Nothing matches.' : 'Nothing here.'));
      for (const a of shown) {
        const note = [a.info.version && `Version ${a.info.version}`, a.info.lastUsed ? `last opened ${day(a.info.lastUsed)}` : 'no record of when it was last opened'].filter(Boolean).join(' · ');
        const line = el('div', 'apps-row'), open = v.open.has(a.app.id);
        line.append(row(a.app, a.app.name, note, a.bytes, (on) => { if (on) v.open.add(a.app.id); tick([a.app, ...a.data], on); }));
        if (a.data.length) {
          const more = api.button('chip-btn', open ? 'Hide data' : R.plural(a.data.length, 'data item'), () => { if (open) v.open.delete(a.app.id); else v.open.add(a.app.id); draw(); });
          more.setAttribute('aria-expanded', String(open)); line.append(more);
        }
        list.append(line);
        if (!open || !a.data.length) continue;
        const box = el('div', 'apps-data');
        for (const i of a.data) box.append(row(i, i.name, i.detail || '', i.bytes, (on) => tick([i], on)));
        list.append(box);
      }
      const ids = picked(), set = new Set(ids), items = all.flatMap((a) => [a.app, ...a.data]).filter((i) => set.has(i.id));
      const b = api.button('chip-btn main', 'Uninstall', async () => { b.disabled = true; await api.remove(ids); b.disabled = false; });
      b.disabled = !ids.length;
      foot.append(el('span', null, ids.length ? `${R.plural(items.filter((i) => i.kind === 'App').length, 'app')}, ${R.plural(ids.length, 'item')} in all · ${R.human(R.bytes(items))}` : 'No apps selected'), b);
    }
    find.oninput = () => { v.query = find.value; draw(); };
    sort.onchange = () => { v.sort = sort.value; draw(); };
    draw();
  }

  async function check(api) {
    const mine = v; if (mine.busy) return;
    Object.assign(mine, { busy: true, out: null, view: 'updates' }); api.refresh();
    const out = await api.act('checkUpdates');
    mine.busy = false;
    if (out && out.ok) mine.out = out; else mine.view = 'tiles';
    if (v !== mine) return;
    if (!out || !out.ok) api.toast((out && out.error) || 'The check could not finish.');
    api.refresh();
  }
  function updates(host, _result, api) {
    const { el, R } = api, p = pane(host, api, 'Updates', ...(v.busy ? [] : [api.button('chip-btn', 'Check again', () => check(api))]));
    p.append(el('p', 'apps-note', PROMISE));
    if (v.busy || !v.out) { p.append(el('p', 'none', 'Checking for newer versions…')); return; }
    const act = async (name, arg, said) => { const r = await api.act(name, arg); if (!r.ok) api.toast(r.error); else if (said) api.toast(said); };
    const HOW = {
      app: (u) => ['Open app', () => act('openApp', u.id, `Look for the update option inside ${u.name}.`)],
      store: () => ['App Store', () => act('openStore')],
      brew: (u) => ['Copy command', () => navigator.clipboard.writeText(u.command).then(() => api.toast('Copied. Paste it into Terminal to update.'), () => api.toast(`Run this in Terminal: ${u.command}`))],
    };
    for (const u of v.out.updates) {
      const line = el('div', 'file'), what = el('span', 'file-what'), [label, fn] = HOW[u.how](u);
      what.append(el('b', null, u.name), el('small', null, `${u.from} → ${u.to}${u.how === 'brew' ? ' · Homebrew' : ''}`));
      const b = api.button('chip-btn', label, fn); b.setAttribute('aria-label', `${label}: ${u.name}`);
      line.append(what, b); p.append(line);
    }
    if (!v.out.updates.length) p.append(el('p', 'none', v.out.checked ? `No newer version of the ${R.plural(v.out.checked, 'app')} that could be checked.` : 'None of your apps could be checked.'));
    if (v.out.unchecked) p.append(el('p', 'apps-note', `${R.plural(v.out.unchecked, 'app')} could not be checked. They may have updates; look inside each app.`));
  }

  const count = (n, word) => `${n.toLocaleString('en-US')} ${word}${n === 1 ? '' : 's'}`;
  Care.define({ id: 'apps', nav: 'Applications', title: 'Applications', tagline: 'Remove apps completely, and see which ones have a newer version.',
    features: ['Uninstall an app together with its data', 'Find what deleted apps left behind', 'Check for newer versions'], verb: 'Going through your apps…',
    noRun: true, // the round button would act on ticks from every list; each list here has its own button
    summary(result) {
      const n = appsOf(result).length;
      return { headline: n ? `${count(n, 'app')} on this Mac` : 'No apps to list', sub: 'Nothing is removed until you choose it and confirm.' };
    },
    render(host, result, api) {
      fresh(result);
      host.append(api.el('style', null, CSS));
      ({ tiles, uninstall, updates })[v.view](host, result, api);
    },
    smart(result) {
      const left = group(result, 'leftovers').items.length;
      return { value: count(appsOf(result).length, 'app'), sub: left ? `${count(left, 'leftover')} to review` : result.limits && result.limits.length ? 'Some areas could not be checked' : 'No leftovers found', ids: [] };
    } });
})();
