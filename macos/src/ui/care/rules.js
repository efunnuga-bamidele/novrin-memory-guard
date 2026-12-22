'use strict';
// The care window's rules without a DOM, so node --test can pin them.
(function (root) {
  function human(n) {
    n = Number(n) || 0;
    if (n >= 1e9) return `${(n / 1e9).toFixed(1)} GB`;
    if (n >= 1e6) return `${Math.round(n / 1e6)} MB`;
    return `${Math.max(n > 0 ? 1 : 0, Math.round(n / 1e3))} KB`;
  }
  const plural = (n, one, many) => `${n.toLocaleString('en-US')} ${n === 1 ? one : many || `${one}s`}`;
  const itemsOf = (result, groupIds) => ((result && result.groups) || []).filter((g) => !groupIds || groupIds.includes(g.id)).flatMap((g) => g.items);
  const tickable = (it) => it.blocked == null;
  const bytes = (items) => items.reduce((n, i) => n + (i.bytes || 0), 0);
  const defaults = (result) => new Set(itemsOf(result).filter((i) => tickable(i) && i.selected).map((i) => i.id));
  /** Ticking everything in a list leaves one copy of each duplicate set unticked (the first listed). */
  function tickAll(items, ticked, on) {
    const out = new Set(ticked), kept = new Set();
    for (const i of items) {
      if (!on) { out.delete(i.id); continue; }
      if (!tickable(i)) { if (i.set) kept.add(i.set); continue; }
      if (i.set && !kept.has(i.set)) { kept.add(i.set); out.delete(i.id); continue; }
      out.add(i.id);
    }
    return out;
  }
  const SORTS = { size: (a, b) => b.bytes - a.bytes, name: (a, b) => a.name.localeCompare(b.name), date: (a, b) => (a.date || 0) - (b.date || 0) };
  /** The manager's list. Duplicate sets stay together whatever the order. */
  function list(items, { query = '', sort = 'size', kind = null, only = null } = {}) {
    const q = query.trim().toLowerCase();
    const out = items.filter((i) => (!q || i.name.toLowerCase().includes(q) || String(i.path || '').toLowerCase().includes(q))
      && (!kind || i.kind === kind) && (!only || only.has(i.id)));
    if (out.some((i) => i.set)) {
      const sets = new Map();
      for (const i of out) { const k = i.set || i.id; if (!sets.has(k)) sets.set(k, []); sets.get(k).push(i); }
      return [...sets.values()].sort((a, b) => SORTS[sort](a[0], b[0])).flat();
    }
    return out.sort(SORTS[sort] || SORTS.size);
  }
  const kinds = (items) => [...new Set(items.map((i) => i.kind).filter(Boolean))].sort();
  /** The result after a removal: the gone items leave, and a lone survivor of a duplicate set leaves too. */
  function without(result, removed) {
    const gone = new Set(removed);
    return { ...result, groups: result.groups.map((g) => {
      let items = g.items.filter((i) => !gone.has(i.id));
      const left = {};
      for (const i of items) if (i.set) left[i.set] = (left[i.set] || 0) + 1;
      items = items.filter((i) => !i.set || left[i.set] > 1);
      return { ...g, items };
    }) };
  }
  const place = (p) => { const parts = String(p || '').split('/').filter(Boolean); return (parts[0] === 'Users' ? parts.slice(2, -1) : parts.slice(0, -1)).join(' › ') || (p ? 'Home' : ''); };
  /** Whether every scan answered in full: none failed or was stopped, and none left something out. */
  const whole = (results) => results.every((r) => r && !r.error && !r.stopped && !(r.limits || []).length && !(r.groups || []).some((g) => g.unread));
  /** The items with each path once: a file can be listed in several groups. */
  const once = (items) => [...new Map(items.map((i) => [i.path || i.id, i])).values()];
  /** Smart Care's headline. `ready`: how many ticked items would go. `found`: how many were found, ticked or not. */
  function verdict(results, ready, found) {
    const all = whole(results);
    if (ready) return { headline: 'Here is what can be tidied up', sub: `Clean removes only the ticked areas, after you confirm.${all ? '' : ' Some areas could not be fully checked.'}` };
    const sub = 'Review any area for more you can remove yourself.';
    return { headline: found ? 'Nothing is ticked' : all ? 'Your Mac looks tidy' : 'Not everything could be checked', sub };
  }
  const api = { once, verdict, whole, human, plural, itemsOf, tickable, bytes, defaults, tickAll, list, kinds, without, place };
  if (typeof module === 'object' && module.exports) module.exports = api; else root.careRules = api;
}(typeof window === 'undefined' ? globalThis : window));
