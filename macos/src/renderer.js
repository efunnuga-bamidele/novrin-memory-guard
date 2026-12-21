'use strict';
// The window: five tiles, the Quit-an-app and log sheets, and Settings. Rules live in view.js.
const V = window.view;
const $ = (id) => document.getElementById(id);
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
let st = null, prefs = null;

function sheet(id, show) {
  $(id).classList.toggle('open', show);
  if (show) $(id).querySelector('.done').focus();
}
for (const s of document.querySelectorAll('.scrim')) {
  s.addEventListener('click', (e) => { if (e.target === s || e.target.classList.contains('done')) sheet(s.id, false); });
}
document.addEventListener('keydown', (e) => { if (e.key === 'Escape') for (const s of document.querySelectorAll('.scrim.open')) sheet(s.id, false); });

function tiles() {
  $('headline').textContent = st.check.headline;
  const box = $('tiles'); box.replaceChildren();
  const byId = Object.fromEntries(st.check.tiles.map((t) => [t.tile, t]));
  for (const meta of V.TILES) {
    const t = byId[meta.id];
    if (!t) continue;
    const d = el('section', `tile ${t.tone}`);
    d.style.setProperty('--c2', meta.c[1]);
    d.setAttribute('aria-label', meta.name);
    const steps = el('div', 'steps');
    for (const [k, v] of t.steps) { const r = el('div'); r.append(el('span', null, k), el('span', null, v)); steps.append(r); }
    const chip = el('div', 'chiprow'); const dot = el('span', 'dot'); dot.style.background = V.toneColor(t.tone);
    chip.append(dot, el('span', 'chip', t.chip));
    if (meta.action) { const b = el('button', 'pill', meta.action); b.onclick = () => (meta.id === 'apps' ? openApps() : openLog()); chip.append(b); }
    d.append(el('div', 'name', meta.name), steps, el('div', 'grow'), el('div', 'result', t.result), el('div', 'sub', t.sub), chip);
    box.append(d);
  }
}

function openApps() { $('appsError').textContent = ''; appsList(); sheet('appsSheet', true); }
function appsList() {
  const list = $('appsList'); list.replaceChildren();
  if (!st.groups.length) { list.append(el('div', 'empty', 'No apps to show right now.')); return; }
  for (const g of st.groups) {
    const r = el('div', 'row'); const w = el('div', 'what');
    w.append(el('b', null, g.name), el('span', null, V.appValue(g)));
    r.append(w);
    if (g.closable) {
      const b = el('button', 'pill', 'Quit'); b.setAttribute('aria-label', `Quit ${g.name}`);
      b.onclick = async () => {
        b.disabled = true;
        const res = await window.guard.quit(g.id); // main asks the person to confirm first
        if (res.error) $('appsError').textContent = res.error;
        b.disabled = false;
        await window.guard.refresh();
      };
      r.append(b);
    } else r.append(el('span', 'why', V.reasonText(g)));
    list.append(r);
  }
}
function openLog() { $('log').textContent = st.explain.join('\n'); sheet('logSheet', true); }

async function save(change) { prefs = await window.guard.settings(change); settingsRows(); window.guard.refresh(); }
function settingsRows() {
  $('warnLow').checked = prefs.warnLow;
  $('openAtLogin').checked = prefs.openAtLogin;
  const box = $('budgets'); box.replaceChildren();
  const rows = V.budgetRows(st, prefs);
  if (!rows.length) box.append(el('div', 'empty', 'No apps to show right now.'));
  for (const row of rows) {
    const r = el('div', 'row'); const w = el('div', 'what');
    w.append(el('b', null, row.name), el('span', null, V.budgetLine(row)));
    const minus = el('button', 'sq', '−'); const plus = el('button', 'sq', '+');
    minus.setAttribute('aria-label', `${V.budgetStep(row.budget, row.bytes, -1) == null ? 'Remove' : 'Lower'} the budget for ${row.name}`);
    plus.setAttribute('aria-label', `Raise the budget for ${row.name}`);
    minus.disabled = row.budget === null;
    plus.disabled = V.budgetStep(row.budget, row.bytes, 1) == null;
    minus.onclick = () => save({ budgets: V.stepBudgets(prefs.budgets, row, -1) });
    plus.onclick = () => save({ budgets: V.stepBudgets(prefs.budgets, row, 1) });
    r.append(w, minus, plus); box.append(r);
  }
  const mbox = $('muted'); mbox.replaceChildren();
  const muted = V.mutedRows(st, prefs);
  if (!muted.length) mbox.append(el('div', 'empty', 'No muted apps.'));
  for (const m of muted) {
    const r = el('div', 'row'); const w = el('div', 'what');
    w.append(el('b', null, m.name), el('span', null, 'No growing-app or budget warnings'));
    const b = el('button', 'pill', 'Unmute'); b.setAttribute('aria-label', `Unmute ${m.name}`);
    b.onclick = () => save({ muted: prefs.muted.filter((id) => id !== m.id) });
    r.append(w, b); mbox.append(r);
  }
}
async function openSettings() { prefs = await window.guard.settings(); settingsRows(); sheet('settingsSheet', true); }
$('warnLow').onchange = (e) => save({ warnLow: e.target.checked });
$('openAtLogin').onchange = (e) => save({ openAtLogin: e.target.checked });
$('gear').onclick = openSettings;
$('home').onclick = () => { for (const s of document.querySelectorAll('.scrim.open')) sheet(s.id, false); };
$('again').onclick = async (e) => { e.target.disabled = true; await window.guard.refresh(); e.target.disabled = false; };

window.guard.onStatus((next) => {
  st = next;
  tiles();
  if ($('appsSheet').classList.contains('open')) appsList();
  if (prefs && $('settingsSheet').classList.contains('open')) { prefs = { ...prefs, ...st.settings }; settingsRows(); }
});
