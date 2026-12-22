'use strict';
const $ = (id) => document.getElementById(id);
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; e.textContent = text; return e; };
const gb = (n) => `${(n / 1e9).toFixed(n >= 1e11 ? 0 : 1)} GB`;
const gib = (n) => `${(n / 1073741824).toFixed(1)} GB`;
const rate = (n) => (n == null ? '–' : n >= 1e6 ? `${(n / 1e6).toFixed(1)} MB/s` : `${Math.round(n / 1e3)} KB/s`);
function card(id, share, value, sub, warn) {
  const c = $(id);
  c.querySelector('b').textContent = value; c.querySelector('p').textContent = sub;
  c.querySelector('.v').style.strokeDashoffset = share == null ? 1 : 1 - Math.max(0.001, Math.min(1, share));
  c.classList.toggle('warn', !!warn);
}
window.guardMenu.onReading(({ memory, level, groups, cpu, disk, battery, down, up }) => {
  if (memory) {
    const used = 1 - memory.available / memory.total;
    card('mem', used, `${Math.round(used * 100)}%`, `${gib(memory.available)} free`, level !== 'ok');
    $('line').textContent = { ok: 'Memory pressure is low', mild: 'Memory pressure is rising', high: 'Memory is nearly full' }[level] || 'Watching';
    $('top').replaceChildren(...(groups || []).slice(0, 3).map((g) => { const r = el('div', 'app', ''); r.append(el('span', '', g.name), el('em', '', gib(g.bytes))); return r; }));
  }
  card('cpu', cpu == null ? null : cpu / 100, cpu == null ? '–' : `${cpu}%`, 'in use now', cpu >= 90);
  if (disk) card('disk', 1 - disk.free / disk.total, gb(disk.free), `free of ${gb(disk.total)}`, disk.free / disk.total < 0.1);
  if (battery) card('batt', battery.percent / 100, `${battery.percent}%`, battery.charging ? 'charging' : battery.onPower ? 'on power' : battery.left ? `${battery.left} left` : 'on battery', !battery.onPower && battery.percent <= 15);
  else card('batt', null, '–', 'no battery');
  $('down').textContent = rate(down); $('up').textContent = rate(up);
});
for (const b of document.querySelectorAll('[data-open]')) b.onclick = () => window.guardMenu.open(b.dataset.open);
document.addEventListener('keydown', (e) => { if (e.key === 'Escape') window.guardMenu.close(); });
