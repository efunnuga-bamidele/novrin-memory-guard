'use strict';
// Novrin Memory Guard for Mac: the window's rules (no DOM), ported from the Linux plasmoid's logic.js,
// so node --test can pin them. Loaded by index.html as a plain script (window.view) and by tests.
(function (root) {
  const GIB = 1073741824;
  const HALF_GIB = 536870912;

  // c: [c1 highlight, c2 body, c3 shadow], the shared tile palettes.
  const TILES = [
    { id: 'memory', name: 'Memory', c: ['#a5bdff', '#3554d1', '#16206b'] },
    { id: 'apps', name: 'Top apps', c: ['#c4b5fd', '#6d5bd6', '#271d6e'], action: 'Quit an app…' },
    { id: 'swap', name: 'Swap', c: ['#a5f3fc', '#0891b2', '#0b3a52'] },
    { id: 'safety', name: 'Safety net', c: ['#a8dcff', '#3554d1', '#0f8a86'] },
    { id: 'history', name: 'History', c: ['#b8c4ff', '#4f5fe0', '#1c1f6b'], action: 'View log' },
  ];
  const TONES = { ok: '#2dd4bf', attention: '#fbbf24', unknown: '#94a3b8' };
  const toneColor = (tone) => TONES[tone] || TONES.unknown;

  const gb = (bytes) => `${(Number(bytes) / GIB).toFixed(1)} GB`;

  /** "4.1 GB", "4.6 of 4.0 GB budget", plus " · +2.1 GB in 30 min" when it grew by 0.5 GB or more. */
  function appValue(g) {
    let t = typeof g.budget === 'number' && g.budget > 0
      ? `${(Number(g.bytes) / GIB).toFixed(1)} of ${gb(g.budget)} budget` : gb(g.bytes);
    if (typeof g.grew === 'number' && g.grew >= HALF_GIB) t += ` · +${gb(g.grew)} in 30 min`;
    return t;
  }

  const REASONS = {
    terminal: 'Terminal: quitting it ends what runs in it',
    service: 'System: keeps the Mac working',
  };
  /** Why a group has no Quit button ("" when it can be quit). */
  const reasonText = (g) => (g.closable ? '' : REASONS[g.reason] || 'Cannot be quit from Memory Guard');

  /** Budgets: 0.5 GB steps, at least 0.5 GB, at most 1024 GB. The next budget in bytes, or null when
   * there is none that way. Without a budget, + starts at the app's size rounded up to the next
   * 0.5 GB and − is not offered. */
  function budgetStep(budget, bytes, dir) {
    let h;
    if (typeof budget !== 'number' || budget <= 0) {
      if (dir < 0) return null;
      h = Math.max(1, Math.ceil(Number(bytes || 0) / HALF_GIB - 1e-9));
    } else {
      h = dir > 0 ? Math.floor(budget / HALF_GIB + 1e-9) + 1 : Math.ceil(budget / HALF_GIB - 1e-9) - 1;
    }
    return h < 1 || h > 2048 ? null : h * HALF_GIB;
  }
  /** The budgets after one −/+ press (a − below 0.5 GB removes the budget). */
  function stepBudgets(budgets, row, dir) {
    const out = { ...budgets };
    const next = budgetStep(row.budget, row.bytes, dir);
    if (next != null) out[row.id] = next;
    else if (dir < 0) delete out[row.id];
    return out;
  }
  /** The Budgets list: the running apps (kind app), then budgets of apps not running. */
  function budgetRows(status, settings) {
    const budgets = (settings && settings.budgets) || {};
    const seen = {};
    const rows = ((status && status.groups) || []).filter((g) => g.kind === 'app').map((g) => {
      seen[g.id] = true;
      return { id: g.id, name: String(g.name), bytes: g.bytes, budget: g.id in budgets ? budgets[g.id] : null };
    });
    for (const id of Object.keys(budgets).sort()) if (!seen[id]) rows.push({ id, name: id, bytes: null, budget: budgets[id] });
    return rows;
  }
  /** "4.1 GB · No budget", "4.1 GB · 4.5 GB budget", "Not running · 3.0 GB budget". */
  const budgetLine = (row) => `${row.bytes === null ? 'Not running' : gb(row.bytes)} · ${row.budget === null ? 'No budget' : `${gb(row.budget)} budget`}`;
  const nameOf = (status, id) => {
    const g = ((status && status.groups) || []).find((x) => x.id === id);
    return g ? String(g.name) : String(id);
  };
  const mutedRows = (status, settings) => ((settings && settings.muted) || []).map((id) => ({ id, name: nameOf(status, id) }));

  const api = { GIB, TILES, toneColor, gb, appValue, reasonText, budgetStep, stepBudgets, budgetRows, budgetLine, mutedRows, nameOf };
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.view = api;
}(typeof window === 'undefined' ? globalThis : window));
