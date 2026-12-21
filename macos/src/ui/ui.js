'use strict';
// Novrin Memory Guard for Mac: the window's motion and check-up rules (no DOM), ported from the Linux
// plasmoid (contents/ui/logic.js, FullView.qml, main.qml, kit/*.qml) so node --test can pin them.
// Loaded by index.html as a plain script (window.ui) and by main.js and the tests via require.
(function (root) {
  // --- easing: Qt's curves, sampled into CSS linear() so the CSS moves like the QML -------------------
  const EASINGS = {
    linear: (t) => t,
    outCubic: (t) => { const u = t - 1; return u * u * u + 1; },
    inOutSine: (t) => -0.5 * (Math.cos(Math.PI * t) - 1),
    // Easing.OutBack: Qt's default overshoot 1.70158; the tile layout uses overshoot 1.2.
    outBack: (t) => { const u = t - 1, s = 1.70158; return u * u * ((s + 1) * u + s) + 1; },
    outBack12: (t) => { const u = t - 1, s = 1.2; return u * u * ((s + 1) * u + s) + 1; },
  };
  /** A CSS linear() easing of n + 1 samples of a named Qt curve. */
  function cssEasing(name, n = 24) {
    const f = EASINGS[name];
    const pts = [];
    for (let i = 0; i <= n; i++) pts.push(+f(i / n).toFixed(4));
    return `linear(${pts.join(', ')})`;
  }

  // --- timing: every animation, its duration (ms), curve and where it comes from -------------------------
  const TIMING = {
    ringFirst: { ms: 600, ease: 'outCubic', from: 'kit/RoundButton.qml:21 (progress from 0)' },
    ring: { ms: 450, ease: 'outCubic', from: 'kit/RoundButton.qml:21' },
    halo: { ms: 1800, ease: 'inOutSine', from: 'kit/RoundButton.qml:30-35 (scale 1 to 1.06 and back)' },
    face: { ms: 250, ease: 'outBack', from: 'kit/RoundButton.qml:58-59 (pressed 0.95, hover 1.04)' },
    tileFade: { ms: 300, ease: 'linear', from: 'kit/Tile.qml:33-34 (waiting 0.55)' },
    emblemFloat: { ms: 1600, ease: 'inOutSine', from: 'kit/Tile.qml:72-77 (0 to -8 px and back)' },
    spinner: { ms: 900, ease: 'linear', from: 'kit/Tile.qml:143-147' },
    tileMove: { ms: 750, ease: 'outBack12', from: 'FullView.qml:193-196 (x, y, width, height)' },
    switchKnob: { ms: 150, ease: 'linear', from: 'FullView.qml:414' },
    step: { ms: 350, ease: 'linear', from: 'main.qml:142-148 (one check event every 350 ms)' },
    highlight: { ms: 1500, ease: 'linear', from: 'FullView.qml:44 (rail points at a tile)' },
    // Mac additions, in the same curves.
    glowDrift: { ms: 26000, ease: 'inOutSine', from: 'kit/Backdrop.qml glows, drifting' },
    gauge: { ms: 900, ease: 'outCubic', from: 'orb gauge' },
    sheet: { ms: 300, ease: 'outCubic', from: 'kit/Sheet.qml, sliding in' },
    scrim: { ms: 200, ease: 'linear', from: 'kit/Sheet.qml scrim' },
    entrance: { ms: 450, ease: 'outCubic', from: 'tile entrance' },
    stagger: { ms: 70, ease: 'linear', from: 'tile entrance, per tile' },
    bars: { ms: 600, ease: 'outCubic', from: 'top-apps bars' },
    flip: { ms: 450, ease: 'outCubic', from: 'top-apps rows reordering' },
    spark: { ms: 1200, ease: 'outCubic', from: 'history sparkline' },
  };
  const ease = (name) => EASINGS[TIMING[name].ease];

  // --- the check-up: the tiles' steps as Linux `check` events, played back one per TIMING.step ------------
  const TILE_IDS = ['memory', 'apps', 'swap', 'safety', 'history'];
  const VERBS = { memory: 'Reading memory…', apps: 'Finding the biggest apps…', swap: 'Checking swap…',
    safety: 'Checking the safety net…', history: 'Reading the log…' };
  const TONES = ['ok', 'attention', 'unknown'];

  /** core.check(st) -> the events `novrin-memory-guard check` streams on Linux: per tile its steps, then
   * its result; then done. */
  function checkEvents(check) {
    const out = [];
    const tiles = (check && check.tiles) || [];
    for (const id of TILE_IDS) {
      const t = tiles.find((x) => x.tile === id);
      if (!t) continue;
      for (const [label, value] of t.steps || []) out.push({ event: 'step', tile: id, label: String(label), value: String(value) });
      out.push({ event: 'tile', tile: id, result: t.result, sub: t.sub, tone: t.tone, chip: t.chip });
    }
    if (check) out.push({ event: 'done', tone: check.tone, headline: check.headline });
    return out;
  }

  /** What the window shows after the first `shown` events (logic.js replay): per tile its steps and
   * result, the active tile (the first without a result), the steps shown of all steps, and done. */
  function replay(events, shown) {
    const tiles = TILE_IDS.map(() => ({ steps: [], result: null }));
    let stepsShown = 0, stepsTotal = 0, done = null;
    events.forEach((e, n) => {
      const i = TILE_IDS.indexOf(e.tile);
      if (e.event === 'step' && i >= 0) {
        stepsTotal++;
        if (n < shown) { stepsShown++; tiles[i].steps.push({ label: e.label, value: e.value }); }
      } else if (n < shown && e.event === 'tile' && i >= 0) {
        tiles[i].result = { result: String(e.result || ''), sub: String(e.sub || ''),
          tone: TONES.includes(e.tone) ? e.tone : 'unknown', chip: String(e.chip || '') };
      } else if (n < shown && e.event === 'done') {
        done = { tone: TONES.includes(e.tone) ? e.tone : 'unknown', headline: String(e.headline || '') };
      }
    });
    let active = 0;
    while (active < TILE_IDS.length - 1 && tiles[active].result !== null) active++;
    return { tiles, active, stepsShown, stepsTotal, done };
  }
  /** The Check ring's progress, 0..1. */
  const progress = (r) => (r.stepsTotal ? r.stepsShown / r.stepsTotal : 0);

  // --- layout -------------------------------------------------------------------------------------------
  /** Checking (logic.js mgLayout): a 3x3 grid; the active tile spans 2x2 (rows 0-1 for the first three
   * tiles, 1-2 after; columns 0-1 for even tiles, 1-2 for odd); the others fill free cells in reading
   * order. One {r, c, rs, cs} per tile. */
  function checkLayout(active, n = TILE_IDS.length) {
    const r0 = active < 3 ? 0 : 1, c0 = active % 2 === 0 ? 0 : 1, free = [], out = [];
    for (let r = 0; r < 3; r++) for (let c = 0; c < 3; c++) if (!(r >= r0 && r <= r0 + 1 && c >= c0 && c <= c0 + 1)) free.push([r, c]);
    let k = 0;
    for (let i = 0; i < n; i++) {
      if (i === active) { out.push({ r: r0, c: c0, rs: 2, cs: 2 }); continue; }
      const [r, c] = free[k++];
      out.push({ r, c, rs: 1, cs: 1 });
    }
    return out;
  }
  /** Done: 3 columns x 2 rows; Mac has five tiles, so Memory (the orb gauge) takes the first column
   * whole and the other four fill a 2x2 in reading order. */
  function doneLayout() {
    return [{ r: 0, c: 0, rs: 2, cs: 1 }, { r: 0, c: 1, rs: 1, cs: 1 }, { r: 0, c: 2, rs: 1, cs: 1 },
      { r: 1, c: 1, rs: 1, cs: 1 }, { r: 1, c: 2, rs: 1, cs: 1 }];
  }
  /** A cell to pixels in a box of w x h with `rows` rows, 3 columns and `gap` between. */
  function rect(cell, w, h, rows, gap) {
    const cw = (w - 2 * gap) / 3, ch = (h - (rows - 1) * gap) / rows;
    return { x: cell.c * (cw + gap), y: cell.r * (ch + gap), w: cell.cs * cw + (cell.cs - 1) * gap, h: cell.rs * ch + (cell.rs - 1) * gap };
  }

  // --- the orb gauge (assets/memory.svg's arc: centre 60,60, radius 28, from 34,72 over the top to 86,72) --
  const GAUGE = { cx: 60, cy: 60, r: 28 };
  GAUGE.start = (Math.atan2(72 - 60, 34 - 60) * 180) / Math.PI;           // about 155.2 degrees
  GAUGE.sweep = 360 - (GAUGE.start - (Math.atan2(72 - 60, 86 - 60) * 180) / Math.PI); // about 229.6 degrees
  const clamp01 = (x) => (Number.isFinite(x) ? Math.min(1, Math.max(0, x)) : 0);
  /** Used share of memory -> the arc (stroke-dashoffset with pathLength 1), the needle's rotation in
   * degrees (0 = pointing right, clockwise) and the tone: attention from 90% used or a non-ok level. */
  function gauge(used, total, level) {
    const f = total > 0 ? clamp01(used / total) : 0;
    return { fraction: f, dashoffset: +(1 - f).toFixed(4), needle: +(GAUGE.start + f * GAUGE.sweep).toFixed(2),
      percent: Math.round(f * 100), tone: level && level !== 'ok' ? 'attention' : f >= 0.9 ? 'attention' : 'ok' };
  }
  /** The arc's path: from the start angle, sweeping clockwise. */
  function arcPath(sweepDeg = GAUGE.sweep) {
    const { cx, cy, r, start } = GAUGE;
    const p = (deg) => [cx + r * Math.cos((deg * Math.PI) / 180), cy + r * Math.sin((deg * Math.PI) / 180)].map((v) => +v.toFixed(2));
    const [x0, y0] = p(start), [x1, y1] = p(start + sweepDeg);
    return `M${x0} ${y0} A${r} ${r} 0 ${sweepDeg > 180 ? 1 : 0} 1 ${x1} ${y1}`;
  }
  /** A count-up value at time t (ms) of a run of `ms` from a to b, eased. */
  function tween(a, b, t, ms, name = 'outCubic') {
    if (!(ms > 0) || t >= ms) return b;
    return a + (b - a) * EASINGS[name](Math.max(0, t) / ms);
  }

  /** A result's leading number, to count up to: "33.1 GB free" -> {value 33.1, decimals 1, rest " GB free"};
   * null when it does not start with one. */
  function splitNumber(text) {
    const m = /^(\d+(?:\.(\d+))?)(.*)$/s.exec(String(text));
    return m ? { value: Number(m[1]), decimals: m[2] ? m[2].length : 0, rest: m[3] } : null;
  }

  // --- top apps -------------------------------------------------------------------------------------------
  /** Bar lengths 0..1, relative to the biggest app shown. */
  function bars(groups) {
    const max = Math.max(0, ...groups.map((g) => Number(g.bytes) || 0));
    return groups.map((g) => (max > 0 ? clamp01((Number(g.bytes) || 0) / max) : 0));
  }
  /** FLIP: how far each kept row must start from its new place (old top - new top), by id. */
  function flipOffsets(before, after) {
    const out = {};
    for (const id of Object.keys(after)) if (id in before && before[id] !== after[id]) out[id] = before[id] - after[id];
    return out;
  }

  // --- history sparkline ----------------------------------------------------------------------------------
  /** The log's snapshots of the last `days` days as `buckets` values: the highest used share of memory
   * in each slice of time, null where there is no snapshot. */
  function trend(entries, now = Date.now(), days = 7, buckets = 42) {
    const span = days * 86400e3, start = now - span, out = new Array(buckets).fill(null);
    for (const e of entries || []) {
      if (!e || e.kind !== 'snapshot' || !e.memory || !(e.memory.total > 0)) continue;
      const t = Date.parse(e.time);
      if (!(t >= start && t <= now)) continue;
      const i = Math.min(buckets - 1, Math.floor(((t - start) / span) * buckets));
      const v = clamp01((e.memory.total - e.memory.available) / e.memory.total);
      if (out[i] === null || v > out[i]) out[i] = v;
    }
    return out;
  }
  /** The sparkline's path in a w x h box (y = 1 at the top), over the slices that have a value; '' with
   * fewer than two. */
  function sparkPath(values, w, h, pad = 2) {
    const pts = [];
    (values || []).forEach((v, i) => { if (v !== null && v !== undefined) pts.push([i, v]); });
    if (pts.length < 2) return '';
    const n = Math.max(1, values.length - 1);
    return pts.map(([i, v], k) => `${k ? 'L' : 'M'}${+((i / n) * w).toFixed(1)} ${+(pad + (1 - v) * (h - 2 * pad)).toFixed(1)}`).join(' ');
  }

  const api = { EASINGS, cssEasing, TIMING, ease, TILE_IDS, VERBS, checkEvents, replay, progress, checkLayout, doneLayout,
    rect, GAUGE, gauge, arcPath, tween, splitNumber, bars, flipOffsets, trend, sparkPath };
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.ui = api;
}(typeof window === 'undefined' ? globalThis : window));
