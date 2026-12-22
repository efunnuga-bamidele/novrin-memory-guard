'use strict';
// Performance: upkeep tasks, login items, and the switches for what starts in the background.
(function (root) {
  const agentsOf = (result) => root.careRules.itemsOf(result, ['agents']);
  /** The ones that start by themselves: not switched off, and their program is still there. */
  const starting = (result) => agentsOf(result).filter((i) => i.meta.disabled !== true && !i.meta.missing);
  const count = (n) => (n ? root.careRules.plural(n, 'background item') : 'No background items');

  function summary(result) {
    const n = starting(result).length, days = result.data && result.data.uptimeDays;
    return { headline: `${count(n)} ${n === 1 ? 'starts' : 'start'} with your Mac`,
      sub: days ? `Your Mac has been on for ${root.careRules.plural(days, 'day')} without a restart.` : days === 0 ? 'Your Mac was restarted within the last day.' : '' };
  }
  const smart = (result) => ({ value: count(starting(result).length), sub: 'start with your Mac', ids: [] });

  const STYLE = `
#stage:has(.perf){scrollbar-color:rgba(255,255,255,.3) transparent;padding-bottom:36px}.results:has(.perf){justify-content:flex-start}
.perf{max-width:1080px;margin:0 auto;display:grid;gap:26px}.perf h2{font-size:15px;font-weight:600;margin:0 0 4px}.perf .lead{margin:0 0 12px;font-size:13px;color:rgba(255,255,255,.68)}
.perf .cards{grid-template-columns:repeat(auto-fill,minmax(236px,1fr))}.perf .card{min-height:148px;justify-content:flex-start}
.perf .card h2{font-size:16px;max-width:none}.perf .card p{line-height:1.4}.perf .card-row{margin-top:auto;padding-top:12px}
.perf-say{margin-right:auto;font-size:12px;line-height:1.35;color:#ffe1d6}.perf-say.good{color:#fff;font-weight:600;animation:sharpen .35s both}
.perf-spin{width:18px;height:18px;border-radius:50%;background:conic-gradient(#fff 30%,rgba(255,255,255,.25) 0);mask:radial-gradient(circle,transparent 5.5px,#000 6px);animation:spin 1s linear infinite}
.perf-list{padding:6px 16px;border-radius:18px;border:1px solid rgba(255,255,255,.14);background:linear-gradient(150deg,rgba(255,255,255,.12),rgba(255,255,255,.05))}
.perf-row{display:flex;align-items:center;gap:14px;min-height:54px;font-size:13px}.perf-row+.perf-row{border-top:1px solid rgba(255,255,255,.1)}
.perf-row>div{flex:1;min-width:0}.perf-row b,.perf-row small{display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.perf-row b{font-weight:600}.perf-row small{color:rgba(255,255,255,.62);margin-top:2px}
.perf-row em{font-style:normal;color:rgba(255,255,255,.62)}.perf-row .gone{color:var(--hi)}.perf .switch:checked{background:var(--hi)}.perf .switch:disabled{opacity:.5;cursor:default}
@media (prefers-reduced-motion:reduce){.perf *{animation:none!important;transition:none!important}}`;

  const runs = new Map();  // task id -> { busy, ok, error }: a task goes on when its page is left
  let cards = new Map();   // task id -> { row, button } on the page now

  function render(host, result, care) {
    const { el, button, R } = care;
    if (!document.getElementById('perfStyle')) { const s = el('style'); s.id = 'perfStyle'; s.textContent = STYLE; document.head.append(s); }
    const page = el('div', 'perf'), grid = el('div', 'cards');
    cards = new Map();
    const card = (i, title, text, b) => {
      const c = el('section', 'card'), row = el('div', 'card-row'), say = el('span', 'perf-say'); c.style.setProperty('--i', i);
      say.setAttribute('role', 'status'); row.append(say, b); c.append(el('h2', null, title), el('p', null, text), row); grid.append(c);
      return { say, button: b };
    };
    function paint(id) {
      const c = cards.get(id), r = runs.get(id) || {};
      if (!c) return;
      c.button.disabled = !!r.busy; c.button.replaceChildren(r.busy ? el('div', 'perf-spin') : 'Run'); c.button.setAttribute('aria-busy', String(!!r.busy));
      c.say.className = `perf-say${r.ok ? ' good' : ''}`; c.say.textContent = r.busy ? '' : r.ok ? '✓ Done' : r.error || '';
    }
    async function run(id) {
      runs.set(id, { busy: true }); paint(id);
      const out = await care.act('runTask', id);
      runs.set(id, { ok: out.ok, error: out.error }); paint(id);
    }
    result.data.tasks.forEach((t, i) => {
      const b = button('chip-btn', 'Run', () => run(t.id)); b.setAttribute('aria-label', `Run: ${t.name}`);
      cards.set(t.id, card(i, t.name, t.admin ? `${t.why} Asks for your password.` : t.why, b)); paint(t.id);
    });
    card(result.data.tasks.length, 'Login items', 'Apps that open when you log in. macOS keeps this list in System Settings.', button('chip-btn', 'Open Settings', () => care.act('openLoginItems')));
    const upkeep = el('section'); upkeep.append(el('h2', null, 'Upkeep'), el('p', 'lead', 'None of these is needed day to day. Run one when you see the problem it describes.'), grid);

    const items = agentsOf(result), back = el('section'), box = el('div', 'perf-list');
    for (const i of items) {
      const m = i.meta, row = el('div', 'perf-row'), what = el('div');
      what.append(el('b', null, i.name), el('small', null, i.name === m.label ? m.program : m.label)); row.append(what);
      if (m.missing) row.append(el('em', 'gone', 'Its app is gone'));
      if (m.system || m.locked) row.append(el('em', null, m.system ? 'System item' : m.locked));
      else {
        const c = el('input', 'switch'); c.type = 'checkbox'; c.checked = !m.disabled; c.setAttribute('role', 'switch'); c.setAttribute('aria-label', `Let ${i.name} run in the background`);
        c.onchange = async () => {
          c.disabled = true;
          const out = await care.act('setAgent', { label: m.label, on: c.checked });
          if (out.state) Object.assign(m, out.state);
          c.checked = !m.disabled; c.disabled = false;
          if (out.error) care.toast(`${i.name}: ${out.error}`);
        };
        row.append(c);
      }
      box.append(row);
    }
    if (!items.length) box.append(el('div', 'perf-row', 'None were found.'));
    back.append(el('h2', null, `Background items (${items.length})`), el('p', 'lead', 'Small programs that apps start for you. One you switch off stops now and stays off, unless its app turns it back on. System items are only listed.'), box);
    page.append(upkeep, back); host.append(page);
  }

  root.Care.define({ id: 'performance', nav: 'Performance', title: 'Performance', tagline: 'Decide what runs in the background, and fix the odd hiccup.',
    features: ['Background items you can switch off', 'Apps that open at login', 'Upkeep tasks for when something misbehaves'], verb: 'Looking at what starts by itself…', noRun: true, summary, smart, render });
}(typeof window === 'undefined' ? globalThis : window));
