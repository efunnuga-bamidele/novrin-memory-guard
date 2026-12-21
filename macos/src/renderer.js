'use strict';
// The window: the hero (idle), the check-up played tile by tile (check), the results (done); the
// Quit-an-app and log sheets, and Settings. Rules live in view.js (tiles, budgets) and ui/ui.js (motion).
const V = window.view;
const U = window.ui;
const $ = (id) => document.getElementById(id);
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const NS = 'http://www.w3.org/2000/svg';
const svg = (tag, attrs, parent) => {
  const e = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs || {})) e.setAttribute(k, v);
  if (parent) parent.append(e);
  return e;
};
const later = (fn) => requestAnimationFrame(() => requestAnimationFrame(fn)); // after a style pass
const reduced = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
let st = null, prefs = null;

// --- sheets and the rail -------------------------------------------------------------------------------
const RAIL = { appsSheet: 'railApps', logSheet: 'railHistory', settingsSheet: 'gear' };
function rail(id) {
  for (const b of document.querySelectorAll('.rail')) {
    b.classList.toggle('on', b.id === id);
    if (b.id === id) b.setAttribute('aria-current', 'page'); else b.removeAttribute('aria-current');
  }
  $('indicator').style.transform = `translateY(${$(id).offsetTop + 10}px)`;
}
function sheet(id, show) {
  $(id).classList.toggle('open', show);
  if (show) $(id).querySelector('.done').focus();
  const open = document.querySelector('.scrim.open');
  rail(open ? RAIL[open.id] : 'home');
}
for (const s of document.querySelectorAll('.scrim')) {
  s.addEventListener('click', (e) => { if (e.target === s || e.target.classList.contains('done')) sheet(s.id, false); });
}
document.addEventListener('keydown', (e) => { if (e.key === 'Escape') for (const s of document.querySelectorAll('.scrim.open')) sheet(s.id, false); });

function openApps() { $('appsError').textContent = ''; appsList(); sheet('appsSheet', true); }
function appsList() {
  const list = $('appsList'); list.replaceChildren();
  if (!st.groups.length) { list.append(el('div', 'empty', 'No apps to show right now.')); return; }
  const share = U.bars(st.groups);
  st.groups.forEach((g, i) => {
    const r = el('div', 'row'); const w = el('div', 'what');
    const track = el('div', 'track'); const fill = el('div', 'fill'); track.append(fill);
    w.append(el('b', null, g.name), el('span', null, V.appValue(g)), track);
    later(() => { fill.style.transform = `scaleX(${share[i]})`; });
    r.append(w);
    if (g.closable) {
      const b = el('button', 'quit', 'Quit'); b.setAttribute('aria-label', `Quit ${g.name}`);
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
  });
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
    b.onclick = () => save({ unmute: m.id });
    r.append(w, b); mbox.append(r);
  }
}
async function openSettings() { prefs = await window.guard.settings(); settingsRows(); sheet('settingsSheet', true); }
$('warnLow').onchange = (e) => save({ warnLow: e.target.checked });
$('openAtLogin').onchange = (e) => save({ openAtLogin: e.target.checked });
$('gear').onclick = openSettings;
$('home').onclick = () => { for (const s of document.querySelectorAll('.scrim.open')) sheet(s.id, false); };
$('railApps').onclick = () => st && openApps();
$('railHistory').onclick = () => st && openLog();

// --- count-up numbers --------------------------------------------------------------------------------
/** Shows `text`; a leading number counts up from what the element showed before (0 the first time). */
function countUp(node, text) {
  const n = U.splitNumber(text);
  cancelAnimationFrame(node._raf);
  if (!n || reduced()) { node.textContent = text; node._v = n ? n.value : null; return; }
  const from = node._v == null ? 0 : node._v, t0 = performance.now(), ms = U.TIMING.gauge.ms;
  node._v = n.value;
  const frame = (t) => {
    node.textContent = U.tween(from, n.value, t - t0, ms).toFixed(n.decimals) + n.rest;
    if (t - t0 < ms) node._raf = requestAnimationFrame(frame);
  };
  node._raf = requestAnimationFrame(frame);
}

// --- the orb gauge (assets/memory.svg, live) -----------------------------------------------------------
function gaugeEl() {
  const box = el('div', 'gauge');
  const s = svg('svg', { viewBox: '0 0 120 120', 'aria-hidden': 'true' }, box);
  const defs = svg('defs', {}, s);
  const grad = (tag, id, attrs, stops) => {
    const g = svg(tag, { id, ...attrs }, defs);
    for (const [o, c, a] of stops) svg('stop', { offset: o, 'stop-color': c, 'stop-opacity': a }, g);
  };
  grad('linearGradient', 'mg-b', { x1: '0.15', y1: '0', x2: '0.85', y2: '1' }, [['0', '#a5bdff', 1], ['0.48', '#3554d1', 1], ['1', '#16206b', 1]]);
  grad('radialGradient', 'mg-s', { cx: '0.5', cy: '1.05', r: '0.6' }, [['0', '#16206b', 0.9], ['1', '#16206b', 0]]);
  grad('linearGradient', 'mg-h', { x1: '0', y1: '0', x2: '0', y2: '1' }, [['0', '#ffffff', 0.78], ['1', '#ffffff', 0]]);
  const orb = svg('g', { class: 'orb' }, s);
  svg('circle', { cx: 60, cy: 60, r: 46, fill: 'url(#mg-b)' }, orb);
  svg('circle', { cx: 60, cy: 60, r: 46, fill: 'url(#mg-s)' }, orb);
  svg('ellipse', { cx: 60, cy: 36, rx: 30, ry: 18, fill: 'url(#mg-h)' }, orb);
  svg('path', { d: U.arcPath(), fill: 'none', stroke: '#ffffff', 'stroke-opacity': 0.25, 'stroke-width': 7, 'stroke-linecap': 'round' }, s);
  const arcs = ['#2dd4bf', '#fbbf24'].map((c) => svg('path', { class: 'arc', d: U.arcPath(), stroke: c, pathLength: 1,
    'stroke-dasharray': 1, 'stroke-dashoffset': 1 }, s));
  const needle = svg('g', { class: 'needle' }, s);
  svg('path', { d: 'M60 60 L80 60', stroke: '#ffffff', 'stroke-width': 6, 'stroke-linecap': 'round' }, needle);
  svg('circle', { cx: 60, cy: 60, r: 6, fill: '#ffffff' }, s);
  needle.style.transform = `rotate(${U.GAUGE.start}deg)`;
  const num = el('div', 'num'); const b = el('b'); num.append(b, '% used'); box.append(num);
  box.update = (mem, level) => {
    const g = U.gauge(mem.total - mem.available, mem.total, level);
    later(() => {
      for (const a of arcs) a.style.strokeDashoffset = g.dashoffset;
      arcs[0].style.opacity = g.tone === 'ok' ? 1 : 0;
      arcs[1].style.opacity = g.tone === 'ok' ? 0 : 1;
      needle.style.transform = `rotate(${g.needle}deg)`;
    });
    countUp(b, String(g.percent));
    box.setAttribute('aria-label', `${g.percent}% of memory in use`);
  };
  return box;
}

// --- top apps: bars, reordered with FLIP ----------------------------------------------------------------
function barsUpdate(box, groups) {
  const top = groups.slice(0, 4), share = U.bars(top), before = {}, after = {}, rows = {};
  for (const b of box.children) { before[b.dataset.id] = b.offsetTop; rows[b.dataset.id] = b; }
  const next = top.map((g, i) => {
    let b = rows[g.id];
    if (!b) {
      b = el('div', 'bar'); b.dataset.id = g.id;
      const line = el('div', 'line'); line.append(el('span'), el('span'));
      const track = el('div', 'track'); track.append(el('div', 'fill'));
      b.append(line, track);
    }
    b.querySelector('.line span:first-child').textContent = g.name;
    b.querySelector('.line span:last-child').textContent = V.gb(g.bytes);
    b._share = share[i];
    return b;
  });
  box.replaceChildren(...next);
  for (const b of next) after[b.dataset.id] = b.offsetTop;
  for (const [id, off] of Object.entries(U.flipOffsets(before, after))) {
    const b = rows[id];
    b.style.transition = 'none'; b.style.transform = `translateY(${off}px)`;
    void b.offsetTop;
    b.style.transition = ''; b.style.transform = '';
  }
  later(() => { for (const b of next) b.querySelector('.fill').style.transform = `scaleX(${b._share})`; });
}

// --- history: the sparkline --------------------------------------------------------------------------
function sparkUpdate(box, trend) {
  const d = U.sparkPath(trend || [], 200, 44);
  box.hidden = !d;
  box.querySelector('path').setAttribute('d', d);
  if (d && !box.classList.contains('draw')) later(() => box.classList.add('draw'));
}

// --- the check-up ---------------------------------------------------------------------------------------
let phase = 'idle', events = [], shown = 0, timer = null, started = false;
const tiles = []; // per tile: { root, face, body, key, ... }

function tileEl(meta, i) {
  const root = el('section', 'tile waiting'); const face = el('div', 'face');
  root.style.setProperty('--c1', meta.c[0]); root.style.setProperty('--c2', meta.c[1]);
  root.style.setProperty('--c3', meta.c[2]); root.style.setProperty('--i', i);
  root.setAttribute('aria-label', meta.name);
  const art = el('img', 'art'); art.src = `assets/${meta.id}.svg`; art.alt = '';
  const body = el('div', 'body');
  face.append(el('div', 'glowring'), el('div', 'name', meta.name), art, body);
  root.append(face);
  face.addEventListener('animationend', (e) => { if (e.animationName === 'enter') root.classList.remove('enter'); });
  $('tiles').append(root);
  return { root, face, art, body, key: '' };
}

function stepRow(s) {
  const r = el('div', 'step');
  r.append(el('span', 'k', s.label), el('span', 'v', s.value), el('span', 'tick', '✓'));
  r.querySelector('.tick').setAttribute('aria-label', 'done');
  return r;
}

/** One tile's body for its state; rebuilt only when the state changes, else updated in place. */
function tileBody(T, i, state, info) {
  const id = U.TILE_IDS[i], meta = V.TILES[i], rich = phase === 'done';
  const key = `${state}${rich ? ':rich' : ''}`;
  if (T.key !== key) {
    T.key = key;
    const b = el('div', 'body');
    T.body.replaceWith(b); T.body = b;
    T.art.hidden = rich && id === 'memory'; // the gauge is the orb
    if (state === 'waiting') b.append(el('div', 'wait', 'waiting…'));
    else if (state === 'active') {
      const steps = el('div', 'steps'); const reading = el('div', 'step reading');
      reading.append(el('span', 'k', '…'), el('span', 'spin'));
      steps.append(reading);
      b.append(el('div', 'verb', U.VERBS[id]), steps);
      T.steps = steps; T.reading = reading;
    } else {
      if (rich && id === 'memory') { T.gauge = gaugeEl(); b.append(T.gauge); }
      if (rich && id === 'apps') { T.bars = el('div', 'bars'); b.append(T.bars); }
      if (rich && id === 'history') {
        T.spark = svg('svg', { class: 'spark', viewBox: '0 0 200 44', preserveAspectRatio: 'none', 'aria-hidden': 'true' }, b);
        svg('path', { pathLength: 1 }, T.spark);
      }
      const chip = el('div', 'chiprow'); T.dot = el('span', 'dot'); T.chip = el('span', 'chip');
      chip.append(T.dot, T.chip);
      if (rich && meta.action) {
        const p = el('button', 'pill', meta.action);
        p.onclick = () => (id === 'apps' ? openApps() : openLog());
        chip.append(p);
      }
      T.result = el('div', 'result'); T.sub = el('div', 'sub');
      b.append(el('div', 'grow'), T.result, T.sub, chip);
    }
  }
  if (state === 'active') {
    const have = T.steps.querySelectorAll('.step:not(.reading)').length;
    for (const s of info.steps.slice(have)) T.steps.insertBefore(stepRow(s), T.reading);
  } else if (state === 'finished') {
    const r = info.result;
    if (T.result._text !== r.result) { T.result._text = r.result; countUp(T.result, r.result); }
    T.sub.textContent = r.sub; T.chip.textContent = r.chip;
    T.dot.style.background = V.toneColor(r.tone);
    T.root.classList.toggle('attention', r.tone === 'attention');
    if (T.key.endsWith(':rich')) {
      if (id === 'memory') T.gauge.update(st.memory, st.level);
      if (id === 'apps') barsUpdate(T.bars, st.groups || []);
      if (id === 'history') sparkUpdate(T.spark, st.trend);
    }
  }
}

function place(first) {
  const box = $('tiles'), w = box.clientWidth, h = box.clientHeight;
  const r = U.replay(events, shown);
  const cells = phase === 'done' ? U.doneLayout() : U.checkLayout(r.active);
  const rows = phase === 'done' ? 2 : 3;
  tiles.forEach((T, i) => {
    const p = U.rect(cells[i], w, h, rows, 16);
    if (first) T.root.style.transition = 'none';
    T.root.style.transform = `translate(${p.x}px, ${p.y}px)`;
    T.root.style.width = `${p.w}px`; T.root.style.height = `${p.h}px`;
    if (first) { void T.root.offsetTop; T.root.style.transition = ''; }
  });
}

function render() {
  const idle = phase === 'idle';
  $('hero').classList.toggle('hidden', !idle);
  const r = U.replay(events, shown);
  const head = $('headline');
  head.classList.toggle('hidden', phase !== 'done');
  head.textContent = phase === 'done' && r.done ? r.done.headline : '';
  const round = $('round'), ring = $('ring'), p = phase === 'check' ? U.progress(r) : 0;
  round.classList.toggle('running', phase === 'check');
  round.classList.toggle('done', phase === 'done');
  $('halo').classList.toggle('done', phase === 'done');
  $('check').textContent = { idle: 'Check', check: 'Stop', done: 'Check again' }[phase];
  $('check').setAttribute('aria-label', $('check').textContent);
  ring.classList.toggle('first', ring.classList.contains('zero'));
  ring.classList.toggle('zero', p === 0);
  ring.style.strokeDashoffset = 1 - p;
  if (idle) { for (const T of tiles) T.root.classList.remove('shown'); return; }
  const first = !tiles.length || !tiles[0].root.classList.contains('shown');
  if (!tiles.length) V.TILES.forEach((meta, i) => tiles.push(tileEl(meta, i)));
  tiles.forEach((T, i) => {
    const info = r.tiles[i];
    const state = phase === 'done' && info.result ? 'finished'
      : i === r.active && !info.result ? 'active' : info.result ? 'finished' : 'waiting';
    for (const c of ['waiting', 'active', 'finished']) T.root.classList.toggle(c, c === state);
    if (first) T.root.classList.add('shown', 'enter');
    tileBody(T, i, state, info);
  });
  place(first);
}

function tickCheck() {
  if (phase !== 'check' || !events.length) return;
  shown = Math.min(events.length, shown + 1);
  if (shown >= events.length) finish(); else render();
}
function finish() {
  clearInterval(timer); timer = null;
  phase = 'done'; shown = events.length;
  render();
  $('announce').textContent = st.check.headline;
}
async function startCheck(fresh) {
  if (phase === 'check') return;
  clearInterval(timer);
  phase = 'check'; events = []; shown = 0;
  for (const T of tiles) T.key = ''; // the bodies start over
  $('announce').textContent = 'Checking memory…';
  render();
  if (fresh) { try { await window.guard.refresh(); } catch { /* the last status stands */ } }
  if (phase !== 'check' || !st) return; // stopped meanwhile
  events = U.checkEvents(st.check);
  if (reduced()) { finish(); return; }
  render();
  timer = setInterval(tickCheck, U.TIMING.step.ms);
}
function stopCheck() {
  clearInterval(timer); timer = null;
  phase = 'idle'; events = []; shown = 0;
  render();
}
$('check').onclick = () => (phase === 'check' ? stopCheck() : startCheck(true));

new ResizeObserver(() => { if (tiles.length && phase !== 'idle') place(false); }).observe($('tiles'));
rail('home');

window.guard.onStatus((next) => {
  st = next;
  $('liveLine').textContent = `Watching · pressure ${{ ok: 'low', mild: 'rising', high: 'high' }[st.level] || 'unknown'}`;
  $('liveDot').style.background = V.toneColor(st.level === 'ok' ? 'ok' : 'attention');
  if (!started) { started = true; startCheck(false); }
  else if (phase === 'done') { events = U.checkEvents(st.check); shown = events.length; render(); }
  if ($('appsSheet').classList.contains('open')) appsList();
  if (prefs && $('settingsSheet').classList.contains('open')) { prefs = { ...prefs, ...st.settings }; settingsRows(); }
});
