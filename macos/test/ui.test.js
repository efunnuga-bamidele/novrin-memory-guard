'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const U = require('../src/ui/ui');
const core = require('../src/core');
const G = core.GB;

test('ui: Qt curves end where they should; OutBack overshoots', () => {
  for (const f of Object.values(U.EASINGS)) { assert.ok(Math.abs(f(0)) < 1e-12); assert.ok(Math.abs(f(1) - 1) < 1e-12); }
  assert.ok(Math.max(...[...Array(50)].map((_, i) => U.EASINGS.outBack12(i / 50))) > 1.05);
  assert.ok(Math.abs(U.EASINGS.inOutSine(0.5) - 0.5) < 1e-12);
  assert.match(U.cssEasing('outCubic'), /^linear\(0, 0\.1199, .*, 1\)$/);
});

test('ui: the CSS uses the curves and timings of ui.js', () => {
  const css = fs.readFileSync(path.join(__dirname, '../src/style.css'), 'utf8');
  for (const name of Object.keys(U.EASINGS)) {
    const v = `--ease-${name.replace(/[A-Z0-9]+/g, (m) => `-${m.toLowerCase()}`)}: ${U.cssEasing(name)};`;
    assert.ok(css.includes(v), v);
  }
  assert.ok((css.match(/@keyframes /g) || []).length >= 6);
  // The QML's own durations, in seconds, with their curves.
  for (const [k, rule] of [['tileMove', '.75s var(--ease-out-back-12)'], ['face', '.25s var(--ease-out-back)'],
    ['halo', 'halo 1.8s var(--ease-in-out-sine)'], ['emblemFloat', 'float 1.6s var(--ease-in-out-sine)'],
    ['spinner', 'spin .9s linear'], ['ring', 'stroke-dashoffset .45s var(--ease-out-cubic)'], ['switchKnob', 'transform .15s var(--ease-linear)']]) {
    assert.ok(css.includes(rule), `${k}: ${rule}`);
    assert.ok(rule.includes(`${U.TIMING[k].ms / 1000}s`.replace(/^0/, '')), k);
  }
  assert.match(css, /prefers-reduced-motion:reduce/);
});

const status = () => ({
  memory: { total: 16 * G, available: 4 * G, used: 12 * G, compressed: G, compressedOriginal: 2.5 * G },
  level: 'ok', pressureLevel: 'ok', swap: { total: 2 * G, used: 0.5 * G },
  groups: [{ id: 'com.a', name: 'A', bytes: 3 * G }, { id: 'com.b', name: 'B', bytes: G }], groupCount: 2,
  overBudget: [], settings: { warnLow: true }, watching: true, history: { warnings: 0, slowdowns: 0, quits: 0 },
});

test('ui: the check-up as Linux check events, steps then a result per tile, then done', () => {
  const ev = U.checkEvents(core.check(status()));
  assert.deepEqual(ev.slice(0, 5).map((e) => e.event), ['step', 'step', 'step', 'step', 'tile']);
  assert.deepEqual(ev[0], { event: 'step', tile: 'memory', label: 'In use', value: '12.0 of 16.0 GB' });
  assert.equal(ev.at(-1).event, 'done');
  assert.deepEqual([...new Set(ev.filter((e) => e.tile).map((e) => e.tile))], U.TILE_IDS);
  assert.deepEqual(U.TILE_IDS, core.TILES);
  assert.deepEqual(U.checkEvents(null), []);
});

test('ui: replay moves the active tile on as results come and counts progress', () => {
  const ev = U.checkEvents(core.check(status()));
  const r0 = U.replay(ev, 0);
  assert.equal(r0.active, 0); assert.equal(U.progress(r0), 0); assert.equal(r0.done, null);
  const r2 = U.replay(ev, 2);
  assert.deepEqual(r2.tiles[0].steps.map((s) => s.label), ['In use', 'macOS memory pressure']);
  const r5 = U.replay(ev, 5);
  assert.equal(r5.active, 1); assert.equal(r5.tiles[0].result.tone, 'ok');
  const all = U.replay(ev, ev.length);
  assert.equal(U.progress(all), 1); assert.equal(all.active, 4);
  assert.equal(all.done.headline, core.check(status()).headline);
  assert.equal(U.replay([{ event: 'tile', tile: 'memory', tone: 'weird' }], 1).tiles[0].result.tone, 'unknown');
});

test('ui: layouts; the active tile spans 2x2 and nothing overlaps', () => {
  const cells = (l) => l.flatMap((c) => [...Array(c.rs * c.cs)].map((_, k) => `${c.r + Math.floor(k / c.cs)},${c.c + (k % c.cs)}`));
  for (let a = 0; a < 5; a++) {
    const l = U.checkLayout(a);
    assert.deepEqual(l[a], { r: a < 3 ? 0 : 1, c: a % 2 ? 1 : 0, rs: 2, cs: 2 });
    const used = cells(l);
    assert.equal(new Set(used).size, used.length);
    assert.ok(used.every((s) => s.split(',').every((n) => n >= 0 && n < 3)));
  }
  const d = cells(U.doneLayout());
  assert.equal(new Set(d).size, 6); assert.ok(d.every((s) => s[0] < '2'));
  assert.deepEqual(U.rect({ r: 1, c: 1, rs: 1, cs: 2 }, 332, 216, 2, 16), { x: 116, y: 116, w: 216, h: 100 });
});

test('ui: the orb gauge follows memory.svg\'s arc; amber when nearly full or under pressure', () => {
  assert.ok(Math.abs(U.GAUGE.start - 155.22) < 0.01); assert.ok(Math.abs(U.GAUGE.sweep - 229.55) < 0.01);
  assert.equal(U.arcPath(), 'M34.58 71.73 A28 28 0 1 1 85.42 71.73');
  assert.deepEqual(U.gauge(8 * G, 16 * G, 'ok'), { fraction: 0.5, dashoffset: 0.5, needle: 270, percent: 50, tone: 'ok' });
  assert.equal(U.gauge(15 * G, 16 * G, 'ok').tone, 'attention');
  assert.equal(U.gauge(G, 16 * G, 'mild').tone, 'attention');
  assert.equal(U.gauge(1, 0).fraction, 0); assert.equal(U.gauge(20, 10).dashoffset, 0);
  assert.equal(U.tween(0, 10, 0, 900), 0); assert.equal(U.tween(0, 10, 900, 900), 10);
  assert.equal(U.tween(0, 10, 450, 900), 10 * U.EASINGS.outCubic(0.5)); assert.equal(U.tween(3, 7, 5, 0), 7);
  assert.deepEqual(U.splitNumber('33.1 GB free'), { value: 33.1, decimals: 1, rest: ' GB free' });
  assert.deepEqual(U.splitNumber('61% used'), { value: 61, decimals: 0, rest: '% used' });
  assert.equal(U.splitNumber('No swap'), null);
});

test('ui: top-apps bars and FLIP offsets', () => {
  assert.deepEqual(U.bars([{ bytes: 4 }, { bytes: 2 }, { bytes: 0 }]), [1, 0.5, 0]);
  assert.deepEqual(U.bars([{ bytes: 0 }]), [0]);
  assert.deepEqual(U.flipOffsets({ a: 0, b: 40, gone: 80 }, { a: 40, b: 0, c: 80 }), { a: -40, b: 40 });
});

test('ui: the history trend takes the peak use per slice of the last 7 days', () => {
  const now = Date.parse('2026-12-21T12:00:00Z');
  const snap = (h, avail) => ({ kind: 'snapshot', time: new Date(now - h * 3600e3).toISOString(), memory: { total: 100, available: avail } });
  const t = U.trend([snap(1, 60), snap(1.5, 20), snap(200, 0), { kind: 'action', time: snap(1).time }, snap(167, 50)], now);
  assert.equal(t.length, 42);
  assert.equal(t[41], 0.8);     // the peak of the last slice
  assert.equal(t[0], 0.5);      // 167 h ago, the first slice
  assert.equal(t.filter((v) => v !== null).length, 2); // 200 h ago is out of range
  assert.equal(U.sparkPath(t, 200, 44), 'M0 22 L200 10');
  assert.equal(U.sparkPath([null, 0.5], 200, 44), '');
});
