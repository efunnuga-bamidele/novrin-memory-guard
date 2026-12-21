'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const core = require('../src/core');
const fx = (n) => fs.readFileSync(path.join(__dirname, 'fixtures', n), 'utf8');
const GB = core.GB;

test('vm_stat and sysctl from this Mac give memory', () => {
  const vm = core.parseVmStat(fx('vm_stat.txt'));
  assert.equal(vm.pageSize, 16384);
  assert.equal(vm.free, 519216);
  assert.equal(vm.wiredDown, 140992);
  assert.equal(vm.occupiedByCompressor, 0);
  const s = core.parseSysctl(fx('sysctl.txt'));
  assert.equal(s['hw.memsize'], '68719476736');
  const m = core.memory(s['hw.memsize'], vm);
  assert.equal(m.total, 68719476736);
  assert.equal(m.available, (519216 + 1668885 + 69846) * 16384);
  assert.equal(m.used, m.total - m.available);
  assert.equal(core.pressureWord(s['kern.memorystatus_vm_pressure_level']), 'ok');
});

test('swap usage', () => {
  assert.deepEqual(core.parseSwapUsage('total = 0.00M  used = 0.00M  free = 0.00M  (encrypted)'), { total: 0, used: 0 });
  assert.deepEqual(core.parseSwapUsage('total = 2048.00M  used = 1024.50M  free = 1023.50M'), { total: 2048 * 2 ** 20, used: Math.round(1024.5 * 2 ** 20) });
});

test('level: macOS pressure raised by the free-memory rules', () => {
  const mem = (a) => ({ total: 100, available: a });
  assert.equal(core.level(mem(50), 1), 'ok');
  assert.equal(core.level(mem(50), 2), 'mild');
  assert.equal(core.level(mem(50), 4), 'high');
  assert.equal(core.level(mem(9), 1), 'mild');
  assert.equal(core.level(mem(4), 2), 'high');
  assert.equal(core.level(mem(50), undefined), 'ok');
});

test('groups: helpers join their app, terminals keep their children, other users and self are left out', () => {
  const g = core.groups(core.parsePs(fx('ps.txt')), 501, (b) => (b.includes('Chrome') ? 'com.google.Chrome' : null), 990);
  const by = Object.fromEntries(g.map((x) => [x.id, x]));
  assert.equal(by['com.google.Chrome'].bytes, 3500000 * 1024);
  assert.deepEqual(by['com.google.Chrome'].pids, [700, 701]);
  assert.equal(by['com.google.Chrome'].closable, true);
  assert.equal(g[0].id, 'com.google.Chrome');
  assert.equal(by.Terminal.reason, 'terminal');
  assert.equal(by.Terminal.closable, false);
  assert.deepEqual(by.Terminal.pids, [800, 802, 803]);
  assert.equal(by.Finder.kind, 'service');
  assert.equal(by.Finder.closable, false);
  assert.equal(by['process:/opt/homebrew/bin/redis-server'].closable, false); // listed for information only
  assert.equal(by['process:/opt/homebrew/bin/redis-server'].reason, 'service');
  assert.equal(by['process:/usr/local/bin/thing'], undefined);
  assert.ok(!g.some((x) => x.name === 'Slack' || x.name === 'Novrin Memory Guard' || x.name === 'launchd'));
  assert.equal(core.shortName(by['com.google.Chrome']), 'Chrome');
});

test('groups: Memory Guard is left out by pid with its children, whatever its name; terminals are known by bundle id', () => {
  const ps = [
    '10 1 501 100 /Applications/Renamed Guard.app/Contents/MacOS/Renamed Guard',
    '11 10 501 100 /Applications/Renamed Guard.app/Contents/Frameworks/H.app/Contents/MacOS/H',
    '20 1 501 100 /Applications/Novrin Memory Guard.app/Contents/MacOS/Novrin Memory Guard',
    '30 1 501 100 /Applications/Cool Shell.app/Contents/MacOS/Cool Shell',
  ].join('\n');
  const ids = { '/Applications/Cool Shell.app': 'com.mitchellh.ghostty' };
  const g = core.groups(core.parsePs(ps), 501, (b) => ids[b] || null, 10);
  assert.deepEqual(g.map((x) => x.name).sort(), ['Cool Shell', 'Novrin Memory Guard']);
  assert.equal(g.find((x) => x.name === 'Cool Shell').reason, 'terminal');
  assert.equal(g.find((x) => x.name === 'Cool Shell').closable, false);
});

test('ps lines with a start time keep it; lines without one still parse', () => {
  const [a, b] = core.parsePs('  5   1 501 2048 Mon Dec  1 09:05:00 2026 /Applications/X.app/Contents/MacOS/X\n6 1 501 1 /bin/y');
  assert.equal(a.start, 'Mon Dec 1 09:05:00 2026');
  assert.equal(a.comm, '/Applications/X.app/Contents/MacOS/X');
  assert.equal(b.start, '');
  assert.equal(b.comm, '/bin/y');
});

test('a settings change from the window cannot undo a mute made elsewhere', () => {
  const onDisk = core.cleanSettings({ muted: ['a', 'b'] }); // b was muted from a notification; the window still shows only a
  assert.deepEqual(core.applyChange(onDisk, { unmute: 'a' }).muted, ['b']);
  assert.deepEqual(core.applyChange(onDisk, { warnLow: false }).muted, ['a', 'b']);
  assert.deepEqual(core.applyChange(onDisk, { muted: ['a'] }).muted, ['a', 'b']); // a whole stale list is ignored
});

test('budgets mark groups over', () => {
  const g = [{ id: 'a', bytes: 5 * GB }, { id: 'b', bytes: GB }];
  assert.deepEqual(core.budgeted(g, { a: 4 * GB, b: 2 * GB }), ['a']);
  assert.equal(g[1].over, false);
});

test('settings are cleaned field by field', () => {
  assert.deepEqual(core.cleanSettings(null), { warnLow: true, muted: [], budgets: {} });
  assert.deepEqual(core.cleanSettings({ warnLow: 'no', muted: ['b', 'a', 'a', 'bad id', 3], budgets: { x: GB, y: 1, 'z z': GB, w: 1.5 } }),
    { warnLow: true, muted: ['a', 'b'], budgets: { x: GB } });
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mg-'));
  assert.deepEqual(core.loadSettings(dir), core.cleanSettings({}));
  core.saveSettings(dir, { warnLow: false });
  assert.equal(core.loadSettings(dir).warnLow, false);
});

test('log rotates at the limit and reads newest first within the days asked', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mg-'));
  const now = Date.parse('2026-12-21T12:00:00Z');
  core.appendLog(dir, { time: '2026-12-10T12:00:00Z', kind: 'action', what: 'old' }, 1e9);
  core.appendLog(dir, { time: '2026-12-20T12:00:00Z', kind: 'action', what: 'one' }, 1);
  core.appendLog(dir, { time: '2026-12-21T11:00:00Z', kind: 'action', what: 'two' }, 1);
  assert.ok(fs.existsSync(path.join(dir, 'log.1.jsonl')));
  assert.deepEqual(core.readLog(dir, 7, now).map((e) => e.what), ['two', 'one']);
  assert.match(core.isoTime(now), /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d$/);
});

test('growth: grew over 30 minutes and the growing-app rule', () => {
  const t0 = 0, min = 60e3;
  let s = [];
  for (let i = 0; i <= 31; i++) s = core.record(s, [{ id: 'a', bytes: GB + i * 0.06 * GB }], t0 + i * min);
  const now = t0 + 31 * min, bytes = GB + 31 * 0.06 * GB;
  assert.ok(Math.abs(core.grew(s, 'a', bytes, now) - 31 * 0.06 * GB) < 1);
  assert.equal(core.growing(s, { id: 'a', kind: 'app', bytes: 1.9 * GB }, now), null); // under 2 GB now
  assert.ok(core.growing(s, { id: 'a', kind: 'app', bytes: 2.9 * GB }, now) >= 1.5 * GB);
  assert.equal(core.growing(s, { id: 'a', kind: 'process', bytes: 2.9 * GB }, now), null);
  assert.equal(core.record(s, [], now + 10e3), s); // under 50 s: no new sample
  const g = [{ id: 'a', bytes }]; core.annotate(g, s, now + 200e3); assert.equal(g[0].grew, null); // stale
});

test('warnings: low memory every 10 min, budget once until under 90%', () => {
  const m = {}, prefs = { warnLow: true, muted: [], budgets: { a: 2 * GB } };
  const grps = [{ id: 'a', name: 'Alpha', kind: 'app', bytes: 3 * GB, closable: true }];
  let w = core.warnings(m, { lvl: 'high', grps, samples: [], prefs, now: 0 });
  assert.deepEqual(w.map((x) => x.kind), ['low', 'budget']);
  assert.equal(w[1].body, 'Alpha uses 3.0 GB, over the 2.0 GB budget you set.');
  w = core.warnings(m, { lvl: 'high', grps, samples: [], prefs, now: 31 * 60e3 });
  assert.deepEqual(w.map((x) => x.kind), ['low']); // 10 min passed; the budget stays disarmed
  core.warnings(m, { lvl: 'ok', grps: [{ ...grps[0], bytes: GB }], samples: [], prefs, now: 32 * 60e3 }); // under 90%: re-armed
  w = core.warnings(m, { lvl: 'ok', grps, samples: [], prefs, now: 33 * 60e3 });
  assert.deepEqual(w.map((x) => x.kind), ['budget']);
  assert.deepEqual(core.warnings({}, { lvl: 'high', grps, samples: [], prefs: { ...prefs, warnLow: false, muted: ['a'] }, now: 0 }), []);
});

test('check: tiles, words and headline', () => {
  const st = { level: 'ok', pressureLevel: 'ok', memory: { total: 16 * GB, available: 4 * GB, used: 12 * GB, compressed: GB, compressedOriginal: 3 * GB },
    groups: [{ id: 'com.google.Chrome', name: 'Google Chrome', bytes: 4.1 * GB }], groupCount: 1, overBudget: [],
    swap: { total: 0, used: 0 }, watching: true, settings: { warnLow: true }, history: { slowdowns: 0, warnings: 2, quits: 0 } };
  const r = core.check(st);
  assert.deepEqual(r.tiles.map((t) => t.tile), core.TILES);
  assert.equal(r.tiles[0].result, '4.0 GB free');
  assert.equal(r.tiles[1].result, 'Chrome, 4.1 GB');
  assert.equal(r.tiles[1].sub, 'Biggest of 1 app');
  assert.equal(r.tiles[2].steps[2][1], '3.0 to 1');
  assert.equal(r.tiles[4].chip, '2 warnings');
  assert.equal(r.headline, 'Memory is in good shape. One thing needs a look.');
  assert.equal(core.check({ ...st, level: 'high' }).headline, 'Memory is nearly full. Quit an app now.');
  const text = JSON.stringify(r);
  for (const banned of ['virus', 'malware', 'threat', 'protected', 'protection', 'secure', 'anonymous']) assert.ok(!text.toLowerCase().includes(banned));
});

test('history counts and explain', () => {
  const e = [{ time: '2026-12-20T10:00:00Z', kind: 'snapshot', level: 'ok' },
    { time: '2026-12-20T10:01:00Z', kind: 'snapshot', level: 'high', memory: { available: GB }, groups: [{ name: 'Alpha', bytes: 3 * GB }] },
    { time: '2026-12-20T10:02:00Z', kind: 'snapshot', level: 'high' },
    { time: '2026-12-20T10:03:00Z', kind: 'action', action: 'notify', what: 'Warned.' }];
  assert.deepEqual(core.history(e), { warnings: 1, slowdowns: 1, quits: 0 });
  assert.deepEqual(core.explain(e), ['2026-12-20T10:01:00Z: memory nearly full (1.0 GB free). Biggest: Alpha 3.0 GB.', '2026-12-20T10:03:00Z: Warned.']);
  assert.equal(core.freed(GB / 30), 'under 0.1 GB');
  assert.equal(core.join(['a', 'b', 'c']), 'a, b and c');
});
