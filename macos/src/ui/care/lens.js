'use strict';
// Space Lens: the current folder as a list on the left and as bubbles on the right. The layout and the
// ticking rules at the top have no DOM, so node --test can pin them.
(function (root) {
  // --- bubbles -----------------------------------------------------------------------------------------
  /** The two places where a circle of radius r touches both a and b. */
  function touching(a, b, r) {
    const dx = b.x - a.x, dy = b.y - a.y, d = Math.hypot(dx, dy), ra = a.r + r, rb = b.r + r;
    if (!d || d > ra + rb) return [];
    const along = (d * d + ra * ra - rb * rb) / (2 * d), up = Math.sqrt(Math.max(0, ra * ra - along * along));
    const ux = dx / d, uy = dy / d;
    return [1, -1].map((s) => ({ x: a.x + ux * along - uy * up * s, y: a.y + uy * along + ux * up * s, r }));
  }
  /** Circles for `sizes` inside a w x h box, in the same order: [{ x, y, r }]. The area follows the size, except
   * that the smallest keep a radius of 5% of the largest so they can be seen and clicked. Largest first, each
   * goes to the free place touching two others that is nearest the middle, measured in the box's proportions. */
  function layout(sizes, w, h) {
    if (!sizes.length || !(w > 0) || !(h > 0)) return sizes.map(() => ({ x: 0, y: 0, r: 0 }));
    const top = Math.sqrt(Math.max(...sizes)) || 1, gap = 0.02;
    const want = sizes.map((b, i) => ({ i, r: Math.max(0.05, Math.sqrt(Math.max(0, b)) / top) + gap })).sort((a, b) => b.r - a.r || a.i - b.i);
    const put = [];
    for (const { r } of want) {
      if (!put.length) { put.push({ x: 0, y: 0, r }); continue; }
      if (put.length === 1) { const d = put[0].r + r; put.push(w >= h ? { x: d, y: 0, r } : { x: 0, y: d, r }); continue; }
      let best = null, score = Infinity;
      for (let i = 0; i < put.length; i++) for (let j = i + 1; j < put.length; j++) for (const c of touching(put[i], put[j], r)) {
        const s = (c.x / w) ** 2 + (c.y / h) ** 2;
        if (s < score && put.every((p) => Math.hypot(p.x - c.x, p.y - c.y) >= p.r + r - 1e-7)) { best = c; score = s; }
      }
      put.push(best);
    }
    const x0 = Math.min(...put.map((c) => c.x - c.r)), x1 = Math.max(...put.map((c) => c.x + c.r));
    const y0 = Math.min(...put.map((c) => c.y - c.r)), y1 = Math.max(...put.map((c) => c.y + c.r));
    const k = Math.min(w / (x1 - x0), h / (y1 - y0), (0.4 * Math.min(w, h)) / put[0].r);
    const out = new Array(sizes.length);
    put.forEach((c, n) => { out[want[n].i] = { x: w / 2 + (c.x - (x0 + x1) / 2) * k, y: h / 2 + (c.y - (y0 + y1) / 2) * k, r: (c.r - gap) * k }; });
    return out;
  }

  // --- ticking: a folder covers everything inside it -----------------------------------------------------
  /** The ticked folder that `path` sits in, or null. `paths` is a Set. */
  function cover(path, paths) {
    for (let cut = path.lastIndexOf('/'); cut > 0; cut = path.lastIndexOf('/', cut - 1)) if (paths.has(path.slice(0, cut))) return path.slice(0, cut);
    return null;
  }
  const pathsOf = (ids, byId) => new Set([...ids].filter((id) => byId.has(id)).map((id) => byId.get(id).path));
  /** The ids to remove: never both a folder and something inside it. `byId` is a Map id -> item. */
  function topmost(ids, byId) {
    const paths = pathsOf(ids, byId);
    return [...ids].filter((id) => byId.has(id) && !cover(byId.get(id).path, paths));
  }
  /** `ticked` after ticking or unticking one item; ticking a folder absorbs the ticks inside it. */
  function tick(ticked, id, on, byId) {
    const out = new Set(ticked);
    if (!on) out.delete(id); else out.add(id);
    return new Set(topmost(out, byId));
  }

  function summary(result) {
    const { human } = root.careRules, d = result.data;
    if (!d || !d.tree) return { headline: 'Nothing was measured', sub: '' };
    return { headline: d.tree.unread ? 'Your home folder could not be read' : `Your home folder uses ${d.tree.partial ? 'at least ' : ''}${human(d.tree.bytes)}`,
      sub: d.disk ? `${human(d.disk.free)} free of ${human(d.disk.total)} on this disk` : '' };
  }

  const api = { layout, cover, topmost, tick, summary };
  if (typeof module === 'object' && module.exports) { module.exports = api; return; }

  // --- the page -------------------------------------------------------------------------------------------
  const STYLE = `
#stage:has(.lens){padding-bottom:22px}.results:has(.lens){height:100%;min-height:440px;gap:14px;justify-content:flex-start}
.custom:has(.lens){flex:1;min-height:0}.results:has(.lens) .limits{flex:none;max-height:120px;overflow:auto}
.lens{height:100%;display:grid;grid-template:auto minmax(0,1fr) auto/minmax(270px,34%) minmax(0,1fr);gap:10px 18px;animation:sharpen .5s both .1s}
.lens-trail{grid-column:1/-1;display:flex;align-items:center;gap:2px;min-width:0;font-size:13px}
.lens-trail button{border:0;background:none;padding:5px 9px;border-radius:8px;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;color:rgba(255,255,255,.72)}
.lens-trail button:hover{background:rgba(255,255,255,.1)}.lens-trail [aria-current]{color:#fff;font-weight:600}.lens-trail i{font-style:normal;opacity:.45}
.lens-list{overflow:auto;scrollbar-color:rgba(255,255,255,.3) transparent;padding:6px;border-radius:16px;border:1px solid rgba(255,255,255,.14);background:linear-gradient(150deg,rgba(255,255,255,.12),rgba(255,255,255,.05))}
.lens-row{position:relative;display:flex;align-items:center;gap:10px;height:40px;padding:0 6px 0 10px;border-radius:10px;font-size:13px;transition:background-color .18s}
.lens-row::before{content:"";position:absolute;left:38px;bottom:3px;height:2px;border-radius:2px;width:calc((100% - 76px)*var(--part));background:var(--hi);opacity:.55}
.lens-row.hot{background:rgba(255,255,255,.14)}.lens-row.small{color:rgba(255,255,255,.6)}
.lens-row .tick:indeterminate{background:linear-gradient(#fff,#fff) center/8px 2px no-repeat}
.lens-open{flex:1;min-width:0;height:100%;display:flex;align-items:center;gap:10px;padding:0;border:0;background:none;text-align:left;border-radius:8px}
.lens-open b{flex:1;min-width:0;font-weight:500;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.lens-open em{font-style:normal;color:rgba(255,255,255,.7);font-variant-numeric:tabular-nums}
.lens-open:not(button){cursor:default}.lens-open u{width:12px;text-decoration:none;text-align:center;font-size:17px;opacity:.6;transition:transform .25s}button.lens-open:hover u{transform:translateX(3px);opacity:1}
.lens-find{border:0;background:none;font-size:16px;padding:2px 4px;border-radius:6px;opacity:0}.lens-row:hover .lens-find,.lens-find:focus-visible{opacity:.75}
.lens-note{margin:10px;font-size:12px;line-height:1.45;color:rgba(255,255,255,.65)}
.lens-map{position:relative;overflow:hidden;border-radius:16px}
.lens-layer{position:absolute;inset:0}.lens-layer.gone{pointer-events:none}.lens-layer.gone .bub:not(.chosen){opacity:0;transition:opacity .2s}
.bub{position:absolute;padding:0;border:0;border-radius:50%;display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center;color:#fff;overflow:hidden;
  background:radial-gradient(circle at 32% 22%,rgba(255,255,255,.62),transparent 32%),radial-gradient(circle at 50% 115%,color-mix(in srgb,var(--hi) 75%,transparent),transparent 55%),linear-gradient(150deg,color-mix(in srgb,var(--hi) var(--mix),var(--a)),var(--b));
  box-shadow:inset 0 1px 1px rgba(255,255,255,.6),inset 0 -6px 18px rgba(255,255,255,.12),0 8px 24px rgba(0,0,0,.26);transition:transform .35s cubic-bezier(.3,1.6,.5,1),filter .2s,opacity .2s,box-shadow .2s}
.bub.file-b{filter:saturate(.65)}.bub.rest-b{background:rgba(255,255,255,.1);box-shadow:inset 0 0 0 1px rgba(255,255,255,.25)}.bub.unread-b{background:none;box-shadow:none;outline:1.5px dashed rgba(255,255,255,.6);outline-offset:-2px}
.bub.hot{transform:scale(1.045);filter:brightness(1.18);z-index:1}.bub.picked{box-shadow:inset 0 0 0 3px #fff,0 8px 24px rgba(0,0,0,.26)}.bub:focus-visible{outline:2px solid #fff;outline-offset:2px}
.bub b,.bub em{max-width:82%;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-style:normal;text-shadow:0 1px 4px rgba(0,0,0,.4)}.bub b{font-weight:600}.bub em{font-size:.85em;opacity:.85}
.bub.pop{animation:lens-pop .56s cubic-bezier(.3,1.5,.5,1) backwards;animation-delay:calc(var(--lag) + var(--i)*16ms)}
@keyframes lens-pop{from{opacity:0;transform:translateY(26px) scale(0)}}
.lens-tip{position:absolute;left:50%;bottom:4px;translate:-50% 0;max-width:80%;padding:5px 12px;border-radius:10px;background:rgba(18,12,36,.8);font-size:12px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;opacity:0;transition:opacity .15s;pointer-events:none;z-index:2}.lens-tip.on{opacity:1}
.lens-foot{grid-column:1/-1;display:flex;align-items:center;justify-content:flex-end;gap:12px;height:36px;font-size:13px;font-weight:600}.lens-foot span{margin-right:auto}
.lens-foot .go-remove{background:#fff;color:var(--b)}.lens-foot .go-remove:hover{background:rgba(255,255,255,.86)}
@media (prefers-reduced-motion:reduce){.lens,.lens *{animation:none!important;transition:none!important}}`;
  const ZOOM = { duration: 500, easing: 'cubic-bezier(.45,.05,.25,1)' };
  const calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
  let view = null; // { tree, trail }: where the person was, so coming back to the section returns there

  function render(host, result, care) {
    const { el, button, R } = care;
    if (!document.getElementById('lensStyle')) { const s = el('style'); s.id = 'lensStyle'; s.textContent = STYLE; document.head.append(s); }
    const tree = result.data.tree, items = R.itemsOf(result);
    const byId = new Map(items.map((i) => [i.id, i])), byPath = new Map(items.map((i) => [i.path, i]));
    if (!view || view.tree !== tree) view = { tree, trail: [tree] };
    const { trail } = view, here = () => trail[trail.length - 1];
    const enterable = (n) => n.children && n.children.length > 0;
    const sizeText = (n) => (n.unread ? 'Not read' : `${R.human(n.bytes)}${n.partial ? '+' : ''}`);

    const box = el('div', 'lens'), crumbs = el('div', 'lens-trail'), list = el('div', 'lens-list'), map = el('div', 'lens-map'), foot = el('footer', 'lens-foot');
    const tip = el('div', 'lens-tip'), total = el('span');
    crumbs.setAttribute('role', 'navigation'); crumbs.setAttribute('aria-label', 'Folder path'); total.setAttribute('aria-live', 'polite'); tip.setAttribute('aria-hidden', 'true');
    const clear = button('chip-btn', 'Clear', () => { care.setTicked(new Set()); mark(); });
    const drop = button('chip-btn go-remove', 'Remove', async () => {
      drop.disabled = true; drop.textContent = 'Removing…';
      await care.remove(topmost(care.ticked(), byId));
      drop.textContent = 'Remove'; mark();
    });
    foot.append(total, clear, drop); map.append(tip); box.append(crumbs, list, map, foot); host.append(box);

    let entries = [], rows = [], layer = null, spots = [], size = { w: 0, h: 0 };

    // What is shown for the current folder: its children, then the remainder.
    function fill() {
      const n = here();
      entries = n.children.map((node) => ({ node, item: byPath.get(node.path) }));
      if (n.rest > 0 && n.restCount) entries.push({ node: { name: 'Smaller items', bytes: n.rest, smaller: true } });
      crumbs.replaceChildren(...trail.flatMap((t, i) => {
        const b = button(null, t.name, () => up(i)); if (t === n) b.setAttribute('aria-current', 'page');
        return i ? [el('i', null, '›'), b] : [b];
      }));
      rows = entries.map(({ node, item }, i) => {
        const row = el('div', `lens-row${node.smaller ? ' small' : ''}`); row.dataset.i = i; row.style.setProperty('--part', n.bytes ? node.bytes / n.bytes : 0);
        const c = el('input', 'tick'); c.type = 'checkbox'; c.setAttribute('aria-label', `Select ${node.name}`); c.onchange = () => choose(item, c.checked);
        if (node.smaller) c.style.visibility = 'hidden';
        const open = enterable(node) ? button('lens-open', null, () => enter(i)) : el('span', 'lens-open');
        open.append(el('b', null, node.name), el('em', null, sizeText(node)), el('u', null, enterable(node) ? '›' : ''));
        if (node.partial) open.title = 'Some of it could not be read, so it may be larger.';
        row.append(c, open);
        if (item) { const f = button('lens-find', '⌕', () => window.care.reveal(item.id)); f.title = 'Show in Finder'; f.setAttribute('aria-label', `Show ${node.name} in Finder`); row.append(f); }
        return row;
      });
      list.replaceChildren(...rows); list.scrollTop = 0;
      if (n.unread) list.append(el('p', 'lens-note', 'Memory Guard could not read this folder.'));
      else if (n.partial) list.append(el('p', 'lens-note', 'Some of this could not be read, so the real size may be larger.'));
      else if (!entries.length) list.append(el('p', 'lens-note', 'There is nothing here.'));
    }

    // --- the map: one layer of bubbles for each folder; zooming swaps layers
    function bubbles(lag) {
      const l = el('div', 'lens-layer');
      entries.forEach(({ node, item }, i) => {
        const act = enterable(node) ? () => enter(i) : item ? () => (item.blocked != null ? care.toast(`${node.name}: ${item.blocked}`) : choose(item, !care.ticked().has(item.id))) : null;
        const b = act ? button('bub', null, act) : el('div', 'bub');
        b.dataset.i = i; b.style.setProperty('--i', i); b.style.setProperty('--mix', `${8 + ((i * 37) % 60)}%`);
        if (lag != null) { b.classList.add('pop'); b.style.setProperty('--lag', `${lag}ms`); }
        b.classList.toggle('file-b', !node.dir && !node.smaller); b.classList.toggle('rest-b', !!node.smaller); b.classList.toggle('unread-b', !!node.unread);
        b.setAttribute('aria-label', `${node.name}, ${sizeText(node)}${enterable(node) ? ', open' : ''}`);
        l.append(b);
      });
      layer = l; map.append(l); place();
    }
    function place() {
      spots = layout(entries.map((e) => e.node.bytes), size.w, size.h);
      [...layer.children].forEach((b, i) => {
        const { x, y, r } = spots[i], { node } = entries[i], fits = r >= 26;
        Object.assign(b.style, { left: `${x - r}px`, top: `${y - r}px`, width: `${2 * r}px`, height: `${2 * r}px`, fontSize: `${Math.max(11, Math.min(19, r / 5))}px` });
        b.replaceChildren(...(fits ? [el('b', null, node.name)] : []), ...(r >= 36 ? [el('em', null, sizeText(node))] : []));
      });
    }
    /** Swaps to the current folder's bubbles. `at`: the bubble gone into; `from`: the folder come back out of. */
    function swap({ at, from }) {
      for (const l of map.querySelectorAll('.lens-layer')) if (l !== layer) l.remove();
      const old = layer, spot = at != null && spots[at], still = calm() || !size.w;
      if (at != null) old.children[at].classList.add('chosen');
      old.classList.add('gone'); old.inert = true;
      bubbles(still || from ? null : 140);
      tip.classList.remove('on'); mark();
      const s = spot || (from && spots[entries.findIndex((e) => e.node === from)]);
      if (still || !s) { old.remove(); return; }
      const zoom = `translate(${size.w / 2 - s.x}px,${size.h / 2 - s.y}px) scale(${Math.min(size.w, size.h) / (2 * s.r)})`;
      const whole = { transform: 'none', opacity: 1 };
      if (spot) { old.style.transformOrigin = `${s.x}px ${s.y}px`; old.animate([whole, { transform: zoom, opacity: 0 }], { ...ZOOM, fill: 'forwards' }); }
      else {
        layer.style.transformOrigin = `${s.x}px ${s.y}px`; layer.animate([{ transform: zoom, opacity: 0 }, whole], ZOOM);
        old.style.transformOrigin = '50% 50%';
        old.animate([whole, { transform: `translate(${s.x - size.w / 2}px,${s.y - size.h / 2}px) scale(${(2 * s.r) / Math.min(size.w, size.h)})`, opacity: 0 }], { ...ZOOM, fill: 'forwards' });
      }
      setTimeout(() => old.remove(), ZOOM.duration);
    }
    const settle = () => crumbs.querySelector('[aria-current]').focus({ preventScroll: true }); // the button pressed is gone
    function enter(i) { trail.push(entries[i].node); fill(); swap({ at: i }); settle(); }
    function up(i) { if (i >= trail.length - 1) return; const from = trail[i + 1]; trail.length = i + 1; fill(); swap({ from }); settle(); }

    // --- ticks and highlights, updated in place
    function choose(item, on) { care.setTicked(tick(care.ticked(), item.id, on, byId)); mark(); }
    function mark() {
      const ticked = care.ticked(), paths = pathsOf(ticked, byId), ids = topmost(ticked, byId);
      entries.forEach(({ node, item }, i) => {
        if (!item) return;
        const c = rows[i].firstChild, folder = cover(item.path, paths), on = ticked.has(item.id) || !!folder;
        c.checked = on; c.disabled = !!folder || item.blocked != null;
        c.indeterminate = !on && [...paths].some((p) => p.startsWith(`${item.path}/`));
        c.title = folder ? `Included with ${folder.slice(folder.lastIndexOf('/') + 1)}` : item.blocked || '';
        if (layer) layer.children[i].classList.toggle('picked', on);
      });
      total.textContent = ids.length ? `${R.plural(ids.length, 'item')} selected · ${R.human(R.bytes(ids.map((id) => byId.get(id))))}` : 'Nothing selected';
      clear.hidden = !ids.length; drop.disabled = !ids.length;
    }
    function hot(e) {
      const at = e.type === 'pointerleave' || e.type === 'focusout' ? null : e.target.closest('[data-i]');
      const i = at ? +at.dataset.i : -1;
      rows.forEach((r, n) => r.classList.toggle('hot', n === i));
      if (layer) [...layer.children].forEach((b, n) => b.classList.toggle('hot', n === i));
      if (i >= 0) tip.textContent = `${entries[i].node.name} · ${sizeText(entries[i].node)}`;
      tip.classList.toggle('on', i >= 0);
    }
    for (const pane of [list, map]) for (const type of ['pointerover', 'pointerleave', 'focusin', 'focusout']) pane.addEventListener(type, hot);

    fill(); mark();
    new ResizeObserver(([{ contentRect: r }]) => { // the first call comes once the page is in the window
      if (!r.width || !r.height) return;
      size = { w: r.width, h: r.height };
      if (layer) place(); else { bubbles(calm() ? null : 200); mark(); }
    }).observe(map);
  }

  root.Care.define({ id: 'lens', nav: 'Space Lens', title: 'Space Lens', tagline: 'See which folders fill your disk, and walk into any of them.',
    features: ['Your home folder drawn to size', 'Hidden files counted too', 'Remove what you no longer need'], verb: 'Measuring your folders…', noRun: true, summary, render });
}(typeof window === 'undefined' ? globalThis : window));
