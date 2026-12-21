'use strict';
const names = { memory: 'Memory', apps: 'Top apps', swap: 'Swap', safety: 'Safety net', history: 'History' };
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
window.guard.onStatus((st) => {
  document.getElementById('headline').textContent = st.check.headline;
  const tiles = document.getElementById('tiles'); tiles.replaceChildren();
  for (const t of st.check.tiles) {
    const d = el('div', `tile ${t.tone}`); d.append(el('span', 'chip', t.chip), el('b', null, names[t.tile]), el('div', 'result', t.result), el('div', 'sub', t.sub));
    for (const [k, v] of t.steps) { const s = el('div', 'step'); s.append(el('span', null, k), el('span', null, v)); d.append(s); }
    tiles.append(d);
  }
  const apps = document.getElementById('apps'); apps.replaceChildren();
  for (const g of st.groups) {
    const s = el('div', 'step'); const gb = (g.bytes / 2 ** 30).toFixed(1);
    s.append(el('span', null, `${g.name} · ${gb} GB${g.budget ? ` of ${(g.budget / 2 ** 30).toFixed(1)} GB budget` : ''}`));
    if (g.closable) { const b = el('button', null, 'Quit'); b.onclick = async () => { const r = await window.guard.quit(g.id); if (r.error) alert(r.error); window.guard.refresh(); }; s.append(b); }
    else s.append(el('span', null, g.reason === 'terminal' ? 'Terminal: quitting it ends what runs in it' : 'System'));
    apps.append(s);
  }
  document.getElementById('log').textContent = st.explain.join('\n');
});
document.getElementById('again').onclick = () => window.guard.refresh();
